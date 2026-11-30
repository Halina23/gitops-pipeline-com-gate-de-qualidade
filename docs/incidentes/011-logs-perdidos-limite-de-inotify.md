# 011 - Logs perdidos no Loki pelo limite de inotify da VM

- **Data:** 2026-11-30 (horários em BRT, UTC−3)
- **Tipo:** real, descoberto ao revisar os prints de evidência do painel do Grafana
- **Ambiente:** AWS (efêmero), k3s numa VM Ubuntu; logs coletados pelo Alloy e guardados no Loki
- **Impacto:** trechos de log de vários pods não chegavam ao Loki (o encurtador e a observabilidade, pelo menos). Sem impacto para o usuário do site.
- **Correção:** limites do inotify no playbook `02-k3s-install.yml`

## Resumo

O painel "Logs da aplicação (Loki)" mostrava, entre as linhas do encurtador,
`failed to create fsnotify watcher: too many open files`, a cada minuto. A
mensagem não vinha da aplicação: era o kubelet avisando que não conseguia mais
acompanhar arquivos de log, porque a VM estava com o limite padrão do Ubuntu
para o inotify. Enquanto isso, os logs reais daquele intervalo se perdiam.

## Linha do tempo

| Hora | O que aconteceu |
|---|---|
| 15:03 | Ambiente sobe (12 apps, ~33 pods) |
| 16:31 | Print do painel de logs do Grafana mostra `failed to create fsnotify watcher` repetindo a cada minuto |
| 18:09 | Medição no Loki: 45 linhas do erro nos últimos 10 min; 118 em 30 min (`encurtador` 65, `observabilidade` 53) |
| 18:10:17 | Última linha do erro |
| 18:11 | Playbook do k3s aplicado com os limites novos (sem reiniciar o k3s) |
| 18:21 | 0 linhas do erro nos 10 min seguintes; 20 requisições de teste: 20 de 20 no Loki em ~5 s |
| 19:03 | Desligamento automático encerra a VM, 4 h depois do boot (`Client.InstanceInitiatedShutdown`) |

## Sintomas

- No Loki, linhas `failed to create fsnotify watcher: too many open files` com
  os labels dos pods do encurtador e do Postgres (`job="loki.source.kubernetes.pods"`).
- Nenhum erro visível no site, nas métricas ou nos alertas.

## Diagnóstico

| Comando | O que revelou |
|---|---|
| Consulta no Loki com `\|= "fsnotify"` | As linhas tinham os labels dos pods do encurtador e do Postgres |
| `kubectl -n encurtador logs <pod> \| grep fsnotify` | **Nada**: a mensagem não está nos logs reais dos pods |
| `kubectl -n observabilidade logs ds/alloy \| grep "too many open files"` | Nada: não era erro do próprio Alloy |
| `sysctl fs.inotify.max_user_instances` (na VM) | `128`, o padrão do Ubuntu |

O Alloy coleta os logs pela API do Kubernetes (o equivalente a um
`kubectl logs -f` por container). Para acompanhar cada arquivo de log, o
kubelet abre um observador de arquivos do Linux (inotify). Com ~33 pods, as 128
instâncias se esgotavam; o kubelet devolvia o erro no lugar do log, o Alloy
gravava o erro como se fosse uma linha do pod e tentava de novo um minuto
depois. Os logs daquele intervalo se perdiam.

## Causa raiz

Limite do sistema operacional (inotify) dimensionado para uma máquina comum, não
para um nó Kubernetes com dezenas de pods tendo os logs acompanhados. O número de
pods cresceu fase a fase (observabilidade, Tempo, cert-manager, OpenBao,
External Secrets, monitoramento do Argo CD) sem que o limite fosse revisto.

**Por que demorou a aparecer:** o erro chega como uma linha de log comum, no
meio dos logs da aplicação. Não há alerta sobre logs que deixaram de chegar.

## Correção

Tarefa nova no `infra/ansible/playbooks/02-k3s-install.yml`, antes da instalação do k3s:

```yaml
- name: Aumentar os limites do inotify (logs de muitos pods)
  ansible.posix.sysctl:
    name: "{{ item.nome }}"
    value: "{{ item.valor }}"
    sysctl_file: /etc/sysctl.d/90-k3s-inotify.conf
    reload: true
  loop:
    - { nome: fs.inotify.max_user_instances, valor: "512" }
    - { nome: fs.inotify.max_user_watches, valor: "524288" }
```

O valor vale na hora (sem reiniciar o k3s) e fica gravado para os próximos boots.

## Validação

- Antes: 45 linhas do erro em 10 min. Depois: 0, e a última linha foi às 18:10:17, um minuto antes da correção.
- 20 requisições de teste ao site: 20 de 20 linhas "requisição atendida" no Loki em ~5 s.

## Prevenção e aprendizados

- **Um erro de infraestrutura pode chegar disfarçado de log da aplicação.** Antes
  de procurar um bug no app, conferir se a linha está mesmo no `kubectl logs` do pod.
- **Limites do sistema operacional fazem parte da capacidade do cluster**, como
  CPU e memória: ao adicionar componentes, revisar inotify, arquivos abertos e afins.
- Revisar as evidências com atenção também é uma forma de monitoramento: o
  problema apareceu num print.
- Possível evolução: um alerta (regra do Loki) quando aparecerem linhas
  `failed to create fsnotify watcher`.
