# Evidências

Registros do que foi executado na plataforma: saídas reais de comandos e
observadores, os PRs que fizeram cada mudança e prints. Cada seção aponta para o
postmortem com a história completa.

- Os trechos de log são cópias das saídas, cortadas para caber na tela (`…`).
  **Horários em UTC** (os postmortems usam BRT, UTC−3).
- IPs públicos, senhas, e-mails e a URL do webhook foram omitidos (os IPs que
  aparecem são internos do cluster). O ambiente é efêmero:
  os endereços usados nos testes já não existem.

## Sumário

| Evidência | O que prova | Onde |
|---|---|---|
| [Alertas no Discord](#alertas-no-discord-firing-e-resolved) | Ciclo completo de um alerta: dispara, avisa, resolve | [010](incidentes/010-canal-de-email-dos-alertas-quebrado.md) |
| [Testes das regras de alerta](#testes-das-regras-de-alerta-promtool) | As regras disparam nos cenários das simulações, e só neles | [PR #27](https://github.com/Halina23/gitops-pipeline-com-gate-de-qualidade/pull/27) |
| [Plataforma no ar (30/11)](#plataforma-no-ar-3011) | 12 apps saudáveis, métricas do Argo CD coletadas, 7 regras carregadas | PRs [#30](https://github.com/Halina23/gitops-pipeline-com-gate-de-qualidade/pull/30) a [#32](https://github.com/Halina23/gitops-pipeline-com-gate-de-qualidade/pull/32) |
| [Prevenção antes do merge](#prevenção-antes-do-merge) | As quebras da 008 e da 009 agora são barradas no PR; o alerta do Argo CD pega a armadilha do revert | PRs [#30](https://github.com/Halina23/gitops-pipeline-com-gate-de-qualidade/pull/30), [#31](https://github.com/Halina23/gitops-pipeline-com-gate-de-qualidade/pull/31), [#32](https://github.com/Halina23/gitops-pipeline-com-gate-de-qualidade/pull/32) |
| [Simulação 008](#simulação-008-tag-de-imagem-inexistente) | Deploy quebrado sem derrubar o site; Argo CD preso após o revert | [008](incidentes/008-simulacao-tag-de-imagem-inexistente.md) |
| [Simulação 009](#simulação-009-self-heal-e-falta-de-memória) | Self-heal em ~1 s; OOM que o Kubernetes registra como `Error` | [009](incidentes/009-simulacao-self-heal-e-falta-de-memoria.md) |
| [Incidente 010](#incidente-010-canal-de-e-mail-quebrado) | O canal de e-mail estava quebrado; o teste de ponta a ponta revelou | [010](incidentes/010-canal-de-email-dos-alertas-quebrado.md) |
| [Incidente 011](#incidente-011-logs-perdidos-pelo-limite-de-inotify) | Logs perdidos no Loki; antes e depois da correção | [011](incidentes/011-logs-perdidos-limite-de-inotify.md) |

## Alertas no Discord (FIRING e RESOLVED)

Teste ao vivo da regra `EncurtadorPodTravado`: um pod avulso com uma tag de
imagem inexistente no namespace `encurtador` (fora do Git, então o Argo CD não
mexe nele e o site não é afetado). Depois o pod foi apagado.

![Mensagens do Alertmanager no Discord: FIRING de AlertmanagerClusterFailedToSendAlerts e de EncurtadorPodTravado, depois RESOLVED de EncurtadorPodTravado](evidencias/discord-firing-e-resolved.png)

- **`[FIRING] EncurtadorPodTravado`**: a regra nova, com o texto em português dizendo o que olhar.
- **`[FIRING] AlertmanagerClusterFailedToSendAlerts`**: o aviso de que o e-mail
  estava falhando, que só pôde ser entregue porque passou a existir um segundo canal.
- **`[RESOLVED] EncurtadorPodTravado`**: ~4 min depois de apagar o pod.

Regra no Prometheus, de `pending` a `firing` (observador a cada 20 s):

```text
17:09:01 criando pod
17:09:39 | regra: [EncurtadorPodTravado:pending] | emails enviados: 0
17:14:27 | regra: [EncurtadorPodTravado:pending] | emails enviados: 0
17:14:48 | regra: [EncurtadorPodTravado:firing] | emails enviados: 0
17:15:29 | regra: [EncurtadorPodTravado:firing] | emails enviados: 1
```

O "emails enviados" lia `alertmanager_notifications_total`, que conta
**tentativas**: esse envio tinha falhado (ver o incidente 010 abaixo).

Entrega no Discord depois da correção (sucesso = tentativas − falhas):

```text
19:14:37 | secret_com_discord=1 | discord_ok=0 email_ok=2
19:15:19 | secret_com_discord=1 | discord_ok=2 email_ok=0
```

## Testes das regras de alerta (promtool)

Qualquer pessoa pode reproduzir, sem AWS: `make test-alertas`.

```text
Checking regras-encurtador.yaml
  SUCCESS: 5 rules found

Checking regras-argocd.yaml
  SUCCESS: 2 rules found

Processing test file: encurtador-test.yaml
  SUCCESS

Processing test file: argocd-test.yaml
  SUCCESS
```

**Teste do teste:** com a regra "ingênua" (sem a janela `max_over_time[2m]`), os
cenários das simulações falham exatamente onde as regras padrão falhavam (as
setas são comentários meus):

```text
  FAILED:
    alertname: EncurtadorPodTravado, time: 11m,   ← 008: Job recriado pelo retry do Argo CD
    alertname: EncurtadorPodTravado, time: 14m,   ← 008: segundo Job
    alertname: EncurtadorPodTravado, time: 6m,    ← 009: container reiniciando em CrashLoop
```

## Plataforma no ar (30/11)

Subida depois das melhorias das simulações (PRs #30 a #32).

Argo CD com os 12 apps saudáveis, incluindo o novo `argocd-monitoramento`:

![Argo CD: apps Healthy e Synced, incluindo argocd-monitoramento; filtro mostra 12 Healthy e 0 Degraded](evidencias/argocd-12-apps.png)

Prometheus coletando as métricas do Argo CD (alvo `UP`):

![Prometheus Target health: serviceMonitor/argocd/argocd-application-controller, 1/1 up](evidencias/prometheus-alvo-argocd-up.png)

As 7 regras carregadas: 2 do Argo CD e 5 do encurtador, todas inativas (nada quebrado):

![Prometheus Alerts: grupo argocd com ArgoCDSyncTravado e ArgoCDAppDegradado; grupo encurtador com 5 regras](evidencias/prometheus-regras.png)

Painel RED do encurtador (taxa, erros, duração):

![Grafana: painel RED do encurtador com 0% de erros 5xx, p95 de 4,75 ms e 1 pod pronto](evidencias/grafana-painel-red.png)

Numa subida normal, o sync mais longo ficou aberto ~3 min (o `observabilidade`,
com 1 retry enquanto os CRDs eram instalados). O `ArgoCDSyncTravado` chegou a
`pending` e voltou sozinho, sem disparar: o `for: 15m` tem folga.

## Prevenção antes do merge

As melhorias que vieram das simulações, cada uma provada refazendo a quebra
original.

**Imagem inexistente (008)**, workflow `Imagens` no runner do GitHub
(`make test-imagens`). A mesma troca de um caractere na tag, refeita de forma
temporária:

```text
IGNORADA  ai-gate:0.1.2 (imagem local)
NAO EXISTE ghcr.io/halina23/encurtador-links:sha-f7b8278dc80389fc2d92dabc6b452d7b790247d1
OK        grafana/tempo:3.1.1@sha256:64e2fbd56d9c2b3412a4b430a58ea59e91a670b1e75f920a0c702213ad145044
OK        postgres:18-alpine
::error::1 imagem(ns) não encontrada(s) no registry. Confira a tag (erro de digitação?) e se o CI publicou a imagem.
código de saída: 1
```

**Limite de memória abaixo do uso (009)**, política do Conftest no Quality Gate
(`make test-politicas`). O manifesto exato da 009:

```text
FAIL - app-009.yaml - main - Deployment 'encurtador' container 'encurtador': limite de memoria 40Mi abaixo do minimo de 128Mi medido para este app (annotation gitops-lab/memoria-minima)
30 tests, 29 passed, 0 warnings, 1 failure, 0 exceptions
```

Testes da própria política (`conftest verify`): `11 tests, 11 passed`. Sem a
regra do mínimo por app, os testes da 009 falham:

```text
FAIL - /policy/kubernetes_test.rego -  - data.main.test_009_recusada
FAIL - /policy/kubernetes_test.rego -  - data.main.test_unidade_decimal_abaixo_recusada
11 tests, 9 passed, 0 warnings, 2 failures, 0 exceptions, 0 skipped
```

**Argo CD preso na operação antiga (001, 008, 009)**, regra
`ArgoCDSyncTravado`, que olha se há uma operação de sync aberta. Uma regra
ingênua, que olhasse só o `OutOfSync`, falha justamente na armadilha do revert
(aos 35 min do cenário da 008, com a tela em `Synced`):

```text
  FAILED:
    alertname: ArgoCDSyncTravado, time: 35m,
```

## Simulação 008: tag de imagem inexistente

PRs: [#22](https://github.com/Halina23/gitops-pipeline-com-gate-de-qualidade/pull/22)
(quebra, um caractere da tag) e
[#23](https://github.com/Halina23/gitops-pipeline-com-gate-de-qualidade/pull/23) (revert).

O deploy quebra, mas o site segue no ar (`site=200`, mesmo pod, imagem antiga
`..8dc8`), e o Argo CD mostra o app como **Healthy**:

```text
00:57:45 | site=200 | deploy_img=..8dc8 | Synced/Healthy rev=2b69919… op=Succeeded | encurtador-74698758ff-2cxsf:Running:0 …
00:58:08 | site=200 | deploy_img=..8dc8 | OutOfSync/Healthy rev=8fd867f… op=Running msg=waiting for completion of hook batch/Job/encurtador-migrate | … encurtador-migrate-d9m4p:PodInitializing
00:58:31 | site=200 | deploy_img=..8dc8 | OutOfSync/Healthy rev=8fd867f… op=Running … | … encurtador-migrate-d9m4p:ErrImagePull
00:59:17 | site=200 | deploy_img=..8dc8 | OutOfSync/Healthy rev=8fd867f… op=Running … | … encurtador-migrate-d9m4p:ImagePullBackOff
01:08:44 | site=200 | deploy_img=..8dc8 | OutOfSync/Healthy rev=8fd867f… op=Running retry=1 msg=one or more synchronization tasks completed unsuccessfully. Retrying attempt #1 …
01:09:08 | site=200 | deploy_img=..8dc8 | OutOfSync/Healthy rev=8fd867f… op=Running retry=1 msg=waiting for deletion of hook batch/Job/encurtador-migrate | … encurtador-migrate-pwlfs:PodInitializing
01:19:32 | site=200 | deploy_img=..8dc8 | OutOfSync/Healthy rev=8fd867f… op=Running retry=2 msg=… Retrying attempt #2 …
```

Nenhum alerta em todo o período (`alertas=[]` em todas as linhas do observador).

Depois do merge do revert, a tela diz `Synced/Healthy` com a revisão nova
(`comparado=5a6e2cb`), mas a operação antiga (`op_rev=8fd867f`) segue e cria mais
um Job quebrado:

```text
01:35:30 | Synced/Healthy comparado=5a6e2cb op=Running op_rev=8fd867f retry=3 | encurtador-migrate-djdqm:PodInitializing
01:35:52 | Synced/Healthy comparado=5a6e2cb op=Running op_rev=8fd867f retry=3 | encurtador-migrate-djdqm:ErrImagePull
01:37:15 | Synced/Healthy op=Failed op_rev=8fd867f msg=Operation terminated (retried 3 times). | encurtador-74698758ff-2cxsf:Running
```

O mesmo pod (`encurtador-74698758ff-2cxsf`) serviu o site do começo ao fim.

## Simulação 009: self-heal e falta de memória

PRs: [#24](https://github.com/Halina23/gitops-pipeline-com-gate-de-qualidade/pull/24)
(limite de memória de 40Mi) e
[#25](https://github.com/Halina23/gitops-pipeline-com-gate-de-qualidade/pull/25) (revert).

**Self-heal:** `kubectl scale --replicas=3` às 16:04:37; um segundo depois os
pods extras já estavam encerrando, e o evento do Argo CD registra o sync parcial:

```text
16:04:38 | spec=3 pods=j5sxz:Terminating l52vr:Running zzb22:Terminating  | argo=Synced/Healthy op=Succeeded by=true
…  Normal   OperationCompleted   application/encurtador   Partial sync operation to 5a6e2cb… succeeded
```

**Falta de memória:** o pod novo morre com exit 137 e motivo `Error`, enquanto o
antigo (`l52vr`, 0 reinícios) segue servindo:

```text
16:14:29 | site=200 | Synced/Progressing rev=077eab1 op=Running | progressing=ReplicaSetUpdated | 5b57ffbc9f-ngltz:2026-11-29T16:14:30Z:restarts=2:last=Error/137 74698758ff-l52vr:2026-11-29T16:02:09Z:restarts=0:last=/ | alertas=[]
16:14:52 | site=200 | Synced/Progressing rev=077eab1 op=Running | progressing=ReplicaSetUpdated | 5b57ffbc9f-ngltz:CrashLoopBackOff:restarts=2:last=Error/137 74698758ff-l52vr:2026-11-29T16:02:09Z:restarts=0:last=/ | alertas=[TargetDown:pending,KubePodNotReady:pending]
16:29:47 | site=200 | Synced/Degraded rev=077eab1 op=Running | progressing=ProgressDeadlineExceeded | 5b57ffbc9f-ngltz:CrashLoopBackOff:restarts=7:last=Error/137 74698758ff-l52vr:2026-11-29T16:02:09Z:restarts=0:last=/ | alertas=[TargetDown:firing,KubePodCrashLooping:pending,…]
```

Só o log do kernel do nó (`dmesg`) mostra que foi falta de memória:

```text
[Sun Nov 29 16:19:55 2026] Memory cgroup out of memory: Killed process 31155 (uvicorn) total-vm:66716kB, anon-rss:40268kB, file-rss:16168kB, shmem-rss:0kB, UID:1000 pgtables:168kB oom_score_adj:996
```

```text
ProgressDeadlineExceeded: ReplicaSet "encurtador-5b57ffbc9f" has timed out progressing.
```

Depois do revert, a operação antiga ficou presa de novo (`op_rev=077eab1`); ao
encerrá-la, o sync automático aplicou o revert em 26 s:

```text
16:33:38 | OutOfSync/Degraded comparado=8b7a6f1 op=Running op_rev=077eab1 retry=4 | mem_limit=40Mi | 5b57ffbc9f-ngltz:CrashLoopBackOff:8 74698758ff-l52vr:Running:0
16:37:14 | OutOfSync/Degraded op=Running op_rev=8b7a6f1 msg= | mem=40Mi | 5b57ffbc9f-ngltz:CrashLoopBackOff:9 74698758ff-l52vr:Running:0
16:37:40 | Synced/Healthy op=Succeeded op_rev=8b7a6f1 msg=successfully synced (all tasks run) | mem=256Mi | 74698758ff-l52vr:Running:0
```

## Incidente 010: canal de e-mail quebrado

Log do Alertmanager ao tentar o e-mail (o canal único da época):

```text
err="*email.loginAuth auth: 535 "5.7.8 Username and Password not accepted. … BadCredentials … - gsmtp""
```

A senha entregue ao Alertmanager era idêntica à do arquivo local (comparadas por
hash, sem exibir o valor): a credencial é que tinha sido revogada pelo Google.
A correção ([PR #28](https://github.com/Halina23/gitops-pipeline-com-gate-de-qualidade/pull/28))
e a entrega no Discord estão na [primeira seção](#alertas-no-discord-firing-e-resolved).

## Incidente 011: logs perdidos pelo limite de inotify

O painel de logs do Grafana, antes da correção: a linha do erro aparece entre os
logs do encurtador, a cada minuto.

![Grafana: painel de logs do encurtador com linhas failed to create fsnotify watcher: too many open files](evidencias/grafana-logs-erro-fsnotify.png)

Medições no Loki (horários em UTC). Antes da correção:

```text
linhas fsnotify nos últimos 10m: 45
linhas fsnotify nos últimos 30m: 118
por namespace (30m):
  encurtador 65
  observabilidade 53
21:09:54Z
```

Correção aplicada pelo playbook, sem reiniciar o k3s:

```text
TASK [Aumentar os limites do inotify (logs de muitos pods)] ********************
changed: [gitops-k3s-node] => (item={'nome': 'fs.inotify.max_user_instances', 'valor': '512'})
changed: [gitops-k3s-node] => (item={'nome': 'fs.inotify.max_user_watches', 'valor': '524288'})
fs.inotify.max_user_instances = 512
fs.inotify.max_user_watches = 524288
ActiveEnterTimestamp=Mon 2026-11-30 18:03:26 UTC
```

Depois (a última linha do erro é de um minuto antes da correção):

```text
21:21:53Z
linhas fsnotify nos últimos 10m: 0
última linha fsnotify: 21:10:17Z
```

Coleta completa: 20 requisições de teste ao site, todas no Loki.

```text
20 requisições enviadas
no Loki: 20 de 20 (após ~5s)
```
