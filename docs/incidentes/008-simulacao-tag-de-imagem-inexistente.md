# 008 - Simulação: deploy com tag de imagem inexistente e rollback

- **Data:** 2026-11-28 (horários em BRT, UTC−3)
- **Tipo:** simulação (*game day*): erro de digitação na tag da imagem, seguido de rollback por `git revert`
- **Ambiente:** AWS (efêmero), encurtador gerenciado pelo Argo CD com Kustomize
- **Impacto observado:** nenhum para o usuário (site respondeu 200 o tempo todo); deploy falhando em silêncio por ~40 min
- **PRs:** [#22](https://github.com/Halina23/gitops-pipeline-com-gate-de-qualidade/pull/22) (quebra) e [#23](https://github.com/Halina23/gitops-pipeline-com-gate-de-qualidade/pull/23) (revert)

## Objetivo

Ver o que acontece quando um PR troca a tag do encurtador por uma que não existe
no registry: o site cai? Alguém é avisado? O `git revert` basta para voltar?

## Como foi feito

O PR #22 trocou um único caractere da tag no `manifests/encurtador/kustomization.yaml`
(`sha-...247d0` → `sha-...247d1`). Antes, a consulta direta ao GHCR confirmou
que a tag certa respondia 200 e a quebrada, 404.

O Kustomize aplica a tag nos dois recursos que usam a imagem: o Job de
migrations (hook do Argo CD, wave 1) e o Deployment (wave 2).

## Hipótese (escrita antes)

- O Job de migrations fica em `ImagePullBackOff`; o `backoffLimit` não ajuda,
  porque só conta containers que rodaram e falharam.
- O Deployment não é atualizado: o site continua no ar com a versão anterior.
- Em 10 min o `activeDeadlineSeconds` falha o Job e o Argo CD entra em retry.
- Nenhum alerta do encurtador dispara; as regras padrão são `warning` e vão
  para o receiver `nulo`.
- Depois do revert, o Argo CD pode continuar preso na operação antiga.

## Linha do tempo

| Hora | O que aconteceu |
|---|---|
| 21:57:10 | Merge do PR #22 |
| 21:57:59 | Argo CD detectou a revisão nova e iniciou o sync (~50 s; o ciclo de leitura do Git é de ~3 min) |
| 21:58:08 | Hook `encurtador-migrate` criado; o initContainer (espera o Postgres, outra imagem) rodou normalmente |
| 21:58:31 | Container principal em `ErrImagePull`: `...:sha-...247d1: not found` |
| 21:58:42 | `ImagePullBackOff` |
| Durante | App no Argo CD: `OutOfSync` / **`Healthy`**, operação "waiting for completion of hook". Site 200, mesmo pod, 0 reinícios |
| 22:08:01 | `activeDeadlineSeconds: 600` venceu: Job falhou |
| 22:08:20 | Argo CD: "one or more synchronization tasks completed unsuccessfully. Retrying attempt #1" |
| 22:09:08 | Retry #1 recriou o Job, que falhou do mesmo jeito (retry #2 às 22:20) |
| 22:32:08 | Merge do PR #23 (revert) |
| 22:35:30 | Argo CD leu o revert e passou a mostrar `Synced` / `Healthy`, mas a operação antiga (revisão quebrada) seguiu: o retry #3 criou mais um Job em `ImagePullBackOff` |
| 22:37:13 | Operação antiga encerrada à força: "Operation terminated (retried 3 times)"; o Job quebrado foi removido |
| 22:41:24 | Sync manual da revisão do revert: `successfully synced (all tasks run)`, Job de migrations `Completed` |

## Sintomas

- No Argo CD: `OutOfSync` com saúde `Healthy` durante toda a falha. Na tela
  inicial, nada parecia errado.
- No namespace: um pod `encurtador-migrate-*` em `ImagePullBackOff`, recriado
  a cada retry.
- No site, no Grafana e nos alertas do encurtador: nada.

## Diagnóstico

| Comando | O que revelou |
|---|---|
| `kubectl -n encurtador get events` | `Failed to pull image ... not found`: a tag não existe no registry |
| `kubectl -n argocd get application encurtador -o jsonpath='{.status.operationState}'` | Operação presa no hook, depois em retry, sempre com a revisão `8fd867f` |
| `kubectl -n encurtador get deploy encurtador -o jsonpath='{..image}'` | O Deployment continuava com a tag antiga: a wave 2 nunca foi aplicada |
| Prometheus `/api/v1/alerts` | Só `KubeJobFailed` em `pending`, que sumiu quando o Job foi recriado |

## Causa raiz

Tag de imagem inexistente no Git (erro de digitação). Nada antes do merge
confere se a imagem existe: o Quality Gate valida a estrutura dos manifestos,
não o registry.

**Causas que agravaram:**

- **Detecção:** nenhum alerta chegou a disparar. O `KubeJobFailed` e o
  `KubePodNotReady` exigem 15 min, e cada retry apaga o Job antes disso. Mesmo
  disparando, são `warning`, que vão para o receiver `nulo`. Sem o rollback,
  seriam ~2 h de retries (10 tentativas de ~10 min) sem ninguém saber.
- **Rollback:** o Argo CD termina a operação em andamento antes de olhar a
  revisão nova. Como o Deployment nunca tinha mudado, a revisão do revert já
  batia com o cluster: a tela dizia `Synced`, o histórico nem mostrava a
  revisão quebrada, e por baixo a operação antiga seguia criando Jobs. É a
  mesma causa secundária do [incidente 001](001-deploy-travado-nas-migrations.md).

## Correção

1. PR #23 com `git revert -m 1` do merge do PR #22.
2. Encerramento da operação antiga, o equivalente ao `argocd app terminate-op`:
   ```bash
   kubectl -n argocd patch application encurtador --type merge \
     -p '{"status":{"operationState":{"phase":"Terminating"}}}'
   ```
3. Sync da revisão do revert (como o app já estava `Synced`, o sync automático
   não rodaria sozinho). Um primeiro comando com o SHA abreviado errado gerou
   um aviso "couldn't find remote ref" na interface, sem efeito no cluster; o
   comando com o SHA completo resolveu.

## O que funcionou

- **Sync waves:** a imagem ruim nunca chegou ao Deployment, então o site não caiu.
- **`activeDeadlineSeconds`** (pendência do incidente 001): o Job falhou em
  10 min em vez de travar o sync para sempre.

## Prevenção e aprendizados

- **"Site no ar" não quer dizer "deploy funcionando".** Um deploy pode falhar
  sem afetar o usuário, e justamente por isso precisa de alerta próprio.
- **`Synced` não quer dizer "parado".** Depois de um rollback, conferir também a
  operação (`status.operationState`), não só o status de sincronização.
- Melhorias candidatas:
  - CI conferir se a tag existe no GHCR antes do merge (a mesma consulta 200/404 feita aqui);
  - alerta de sync com falha a partir das métricas do Argo CD;
  - mandar para o e-mail os warnings do namespace `encurtador`.
