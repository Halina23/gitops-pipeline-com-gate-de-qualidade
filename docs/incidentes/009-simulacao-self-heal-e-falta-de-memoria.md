# 009 - Simulação: self-heal e limite de memória abaixo do uso real (OOM)

- **Data:** 2026-11-29 (horários em BRT, UTC−3)
- **Tipo:** simulação (*game day*) em duas partes: mudança manual no cluster (self-heal) e limite de memória baixo demais, seguido de rollback por `git revert`
- **Ambiente:** AWS (efêmero), encurtador com 1 réplica gerenciado pelo Argo CD
- **Impacto observado:** nenhum para o usuário (site respondeu 200 o tempo todo); rollout quebrado por ~26 min
- **PRs:** [#24](https://github.com/Halina23/gitops-pipeline-com-gate-de-qualidade/pull/24) (quebra) e [#25](https://github.com/Halina23/gitops-pipeline-com-gate-de-qualidade/pull/25) (revert)

## Parte 1: self-heal

**Objetivo:** confirmar que uma mudança feita direto no cluster, sem passar
pelo Git, é desfeita pelo Argo CD (`selfHeal: true`).

**Como:** `kubectl -n encurtador scale deploy encurtador --replicas=3`
(o Git define 1 réplica).

| Hora | O que aconteceu |
|---|---|
| 13:04:37 | `scale --replicas=3`: o Kubernetes começou a criar 2 pods |
| 13:04:38 | Argo CD detectou a diferença e iniciou um **sync parcial** (só o Deployment) |
| 13:04:39 | "Partial sync operation ... succeeded": de volta a 1 réplica |
| 13:05:12 | Os 2 pods extras terminaram de encerrar (prazo de 30 s para encerrar com calma) |

- O self-heal levou **~1 segundo**. O Argo CD observa o cluster em tempo real;
  o ciclo de ~3 min vale só para ler o Git.
- O sync parcial não rodou o hook de migrations e não tocou no pod original.
- **Aprendizado:** neste cluster, uma mudança feita na mão dura 1 segundo.
  Toda correção precisa passar pelo Git.

## Parte 2: limite de memória abaixo do uso real

### Objetivo

Ver como a plataforma reage a um deploy que mata o próprio pod por falta de
memória: o site cai? O Argo CD mostra? Alguém é avisado?

### Como foi feito

O encurtador usa ~98Mi em repouso (pico de 100Mi na última hora, pelo
Prometheus). O PR #24 mudou `manifests/encurtador/app.yaml`:

```diff
-            requests: { cpu: 50m, memory: 96Mi }
-            limits: { cpu: 500m, memory: 256Mi }
+            requests: { cpu: 50m, memory: 32Mi }
+            limits: { cpu: 500m, memory: 40Mi }
```

O request também foi reduzido de propósito: com request 96Mi maior que o limit
de 40Mi, o Kubernetes recusaria o manifesto, e o teste seria de validação, não
de falta de memória.

**Achado antes do merge:** o Conftest passou (21/21). As políticas exigem que
o limite de memória **exista**, mas não conferem se o valor faz sentido.

### Hipótese (escrita antes)

- O sync passa (manifesto válido).
- O pod novo é morto ao iniciar (`OOMKilled`, exit 137) e entra em `CrashLoopBackOff`.
- Com 1 réplica, o rolling update (`maxSurge` 1, `maxUnavailable` 0) mantém o pod antigo servindo.
- Após 10 min (`progressDeadlineSeconds`), o Argo CD mostra o app como `Degraded`.
- Os alertas são `warning` e vão para o receiver `nulo`: sem e-mail.
- O sync termina, então o revert funciona sem intervenção.

### Linha do tempo

| Hora | O que aconteceu |
|---|---|
| 13:11:30 | Merge do PR #24 |
| 13:14:04 | Argo CD detectou a revisão nova (~2,5 min) |
| 13:14:29 | Pod novo morreu ao iniciar: **exit 137**, motivo `Error`, 2 reinícios em segundos |
| 13:14:52 | `CrashLoopBackOff`; `KubePodNotReady` e `TargetDown` em `pending` |
| 13:16:02 | `KubePodCrashLooping` em `pending` |
| Durante | Argo CD `Synced` / `Progressing`; pod antigo servindo, 0 reinícios; site 200 |
| 13:24:23 | `ProgressDeadlineExceeded`: Argo CD marcou o app como **`Degraded`** e o sync entrou em retry |
| até ~13:30 | Os três alertas chegaram a `firing`; contador do Alertmanager: **0 e-mails enviados** |
| ~13:30 | Merge do PR #25 (revert) |
| ~13:33 | Argo CD leu o revert (`OutOfSync`), mas a operação antiga seguiu presa (retry #4); limite ainda em 40Mi |
| 13:37:14 | Operação antiga encerrada; o sync automático assumiu a revisão do revert na hora |
| 13:37:40 | `Synced` / `Healthy`, limite de volta a 256Mi, pod quebrado removido |

### Sintomas

- Pod novo em `CrashLoopBackOff` com `Last State: Terminated, Reason: Error, Exit Code: 137`.
- Nenhum log do pod (`kubectl logs --previous` vazio): o processo morria antes de escrever.
- Eventos só com "Readiness probe failed: connection refused" e "Back-off restarting failed container".

### Diagnóstico

| Comando | O que revelou |
|---|---|
| `kubectl -n encurtador get pods` | Pod novo reiniciando, pod antigo intacto |
| `kubectl -n encurtador describe pod` | Exit 137 com motivo `Error`, **não** `OOMKilled` |
| `kubectl logs --previous` | Vazio |
| `sudo dmesg -T \| grep -i oom` (na VM) | `Memory cgroup out of memory: Killed process 31155 (uvicorn) anon-rss:40268kB ... UID:1000` |
| `stat -fc %T /sys/fs/cgroup` | `cgroup2fs`: o nó usa cgroup v2 |

O exit 137 quer dizer "morto com SIGKILL" (128 + 9). Falta de memória é a
causa mais comum, mas não a única. Só o log do kernel confirmou o OOM: o
uvicorn passou dos 40Mi. Com cgroup v2 e containerd, o kubelet às vezes não
recebe a notificação de OOM a tempo e registra o motivo genérico.

### Causa raiz

Limite de memória abaixo do que a aplicação precisa para iniciar, aceito por
todas as checagens antes do merge.

**Causas que agravaram:**

- **Diagnóstico enganoso:** o motivo `Error`, sem logs, aponta para um bug na
  aplicação. Um alerta baseado em `reason="OOMKilled"`
  (`kube_pod_container_status_last_terminated_reason`) não pegaria esse caso.
- **Notificação:** desta vez a falha passou dos 15 min e os alertas **dispararam**,
  mas como `warning` foram para o receiver `nulo`. O sistema viu o problema e
  não avisou ninguém.
- **Rollback:** com o app `Degraded`, o Argo CD considera o sync falho e entra
  em retry, igual ao hook quebrado da 008. A operação antiga ficou presa de novo.

### Correção

1. PR #25 com `git revert --no-commit -m 1` do merge do PR #24 (commit revisado antes).
2. Encerramento da operação antiga (`status.operationState.phase=Terminating`).
   Como o app estava `OutOfSync`, o sync automático aplicou o revert sozinho em 26 s.

O pod original sobreviveu à simulação inteira (0 reinícios): o revert devolveu
o mesmo template, então o Kubernetes manteve o ReplicaSet antigo e só removeu o novo.

## O que funcionou

- **Rolling update com 1 réplica:** o pod novo nunca ficou pronto, então o
  antigo nunca saiu. O site não percebeu nada.
- **`progressDeadlineSeconds`:** transformou "subindo" em `Degraded` em 10 min,
  e o Argo CD passou a mostrar o problema (diferente da 008, em que tudo
  aparecia `Healthy`).
- **Self-heal:** desfez a mudança manual em ~1 s.

## Prevenção e aprendizados

- **Detectar e notificar são etapas diferentes**, e as duas precisam ser testadas.
- **Exit 137 sem `OOMKilled` ainda pode ser OOM:** conferir o `dmesg` do nó ou a
  memória usada perto do limite.
- **Padrão confirmado:** o Argo CD preso na operação antiga aconteceu no
  [001](001-deploy-travado-nas-migrations.md), na [008](008-simulacao-tag-de-imagem-inexistente.md)
  e aqui. Depois de um revert, conferir `status.operationState`.
- Melhorias candidatas:
  - mandar para o e-mail os warnings do namespace `encurtador`;
  - alerta de sync com falha a partir das métricas do Argo CD;
  - `retry.limit` menor no Application do encurtador;
  - política no Conftest com limite mínimo de memória;
  - alerta de memória perto do limite (working set / limite > 90%).
