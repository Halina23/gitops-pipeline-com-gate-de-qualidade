# 010 - Canal de e-mail dos alertas quebrado sem ninguém saber

- **Data:** 2026-11-29 (horários em BRT, UTC−3)
- **Tipo:** real, descoberto durante o teste ao vivo dos alertas novos ([PR #27](https://github.com/Halina23/gitops-pipeline-com-gate-de-qualidade/pull/27))
- **Ambiente:** AWS (efêmero); Alertmanager do kube-prometheus-stack, configuração vinda do OpenBao pelo External Secrets
- **Impacto:** nenhum alerta seria entregue por um período desconhecido (o último envio confirmado foi na [simulação 005](005-simulacao-alerta-por-email.md), em 21/11). Nenhum incidente real ocorreu nesse intervalo.
- **Correção:** [PR #28](https://github.com/Halina23/gitops-pipeline-com-gate-de-qualidade/pull/28), Discord como canal de avisos

## Resumo

O teste ao vivo da regra `EncurtadorPodTravado` mostrou que a regra disparava e
o Alertmanager encaminhava o alerta, mas o Gmail recusava o login: a senha de
app tinha sido revogada pelo Google. Era o único canal de avisos, e nada na
plataforma tinha como avisar da própria falha. Como gerar uma senha nova
dependia de uma verificação presa a um aparelho que não existe mais, os avisos
passaram para um webhook do Discord.

## Linha do tempo

| Hora | O que aconteceu |
|---|---|
| 14:09:01 | Pod avulso com tag inexistente criado no namespace `encurtador` (teste da regra nova) |
| 14:14:48 | `EncurtadorPodTravado` em `firing` (~5 min 47 s) |
| ~14:15 | Alertmanager tenta o e-mail; o contador `alertmanager_notifications_total{integration="email"}` sobe para 1 |
| ~14:20 | Nenhum e-mail chega. O contador tinha sido lido como "enviado", mas ele conta **tentativas** |
| ~14:25 | `alertmanager_notifications_failed_total` também em 1; log com `535 5.7.8 Username and Password not accepted` |
| 14:30 – 15:30 | Tentativas de gerar uma senha de app nova: todas as verificações do Google vão para o aparelho antigo, resetado. O mesmo vale para a segunda conta |
| 16:01 | Webhook de um servidor pessoal do Discord criado e testado direto (HTTP 204) |
| 16:02 | A URL do webhook foi colada por engano no próprio canal e apareceu num print; mensagem apagada e webhook trocado (16:05) |
| ~16:11 | Merge do PR #28; playbook `03-argocd.yml` regrava a configuração no OpenBao (16:13:44) |
| 16:14:37 | ESO atualiza o Secret do Alertmanager (~50 s) |
| 16:14:45 | Alertmanager recarrega a configuração |
| 16:15:19 | 2 avisos entregues no Discord: `EncurtadorPodTravado` e `AlertmanagerClusterFailedToSendAlerts` |
| 16:16:28 | Pod de teste apagado |
| 16:20:26 | `[RESOLVED] EncurtadorPodTravado` entregue no Discord |

## Sintomas

- Regra em `firing` no Prometheus e alerta no receiver `email` do
  Alertmanager, mas nenhum e-mail na caixa de entrada (nem no spam).
- Nenhum alerta, painel ou erro visível fora do log do Alertmanager.

## Diagnóstico

| Comando | O que revelou |
|---|---|
| `sum(alertmanager_notifications_total{integration="email"})` | 1: lido por engano como "enviado". É o total de tentativas |
| `sum(alertmanager_notifications_failed_total{integration="email"})` | 1: a tentativa falhou |
| `kubectl -n observabilidade logs alertmanager-...-0 -c alertmanager \| grep failed` | `535 5.7.8 Username and Password not accepted ... BadCredentials` |
| Hash da senha no Secret x hash do arquivo local `gmail-app-password` | Iguais (16 caracteres): OpenBao e ESO entregaram o valor certo |
| Configuração renderizada no Secret | Destinatário e remetente corretos |

Conclusão: a credencial em si deixou de valer no Google. Senhas de app são
revogadas quando a senha da conta muda, quando a verificação em duas etapas é
alterada, ou numa revisão de segurança.

## Causa raiz

Dependência de um único canal de avisos, cuja credencial expira fora do
controle da plataforma, sem nenhuma verificação de que os avisos chegam.

**Por que ninguém soube:**

- O `Watchdog` prova que Prometheus e Alertmanager estão vivos, não que a
  notificação chega a alguém.
- A plataforma tem um alerta para isso, `AlertmanagerClusterFailedToSendAlerts`
  (crítico, vai para o receiver de avisos). Mas, com um canal só, o aviso de
  "o e-mail está falhando" seria enviado... pelo e-mail.
- O ambiente é efêmero e os alertas do encurtador raramente disparam; a falha
  só apareceria num incidente real.

## Correção

PR #28:

- O receiver `email` virou **`avisos`**, com dois canais opcionais: Discord
  (`discord_configs`) se existir `~/.config/gitops-lab/discord-webhook`, e
  e-mail se existir a senha do Gmail. Cada canal liga ou desliga pelo arquivo
  local, sem mudar o Git.
- A mensagem do Discord segue o padrão do assunto do e-mail:
  `[FIRING] <alerta> - <resumo>` + descrição.
- O playbook exige ao menos um canal e falha com mensagem clara se não houver.
- Validação: `amtool check-config` com o template renderizado em 4 casos (só
  Discord, só e-mail, os dois, nenhum), leitura dos arquivos testada com o
  Ansible, teste direto do webhook (HTTP 204) e o ciclo completo ao vivo
  (`FIRING` e `RESOLVED`).

**Decisão:** o Discord fica como canal oficial de avisos. O e-mail fica
desligado (arquivo `gmail-app-password` vazio); o código continua aceitando
os dois.

## Achado de segurança durante a correção

A URL do webhook foi colada no canal do Discord e apareceu num print. Quem tem
essa URL consegue postar no canal: **um webhook é uma credencial**. Mesmo com
risco baixo (servidor pessoal), a mensagem foi apagada e o webhook trocado. O
README passou a avisar isso na tabela de arquivos locais.

## Prevenção e aprendizados

- **Testar a entrega de ponta a ponta**, não só a regra: o teste ao vivo (pod
  avulso com tag inexistente, sem PR e sem afetar o site) revelou em minutos
  uma falha que existia havia dias.
- **Ler as métricas pelo que elas medem:** `notifications_total` conta
  tentativas; envios com sucesso são `notifications_total − notifications_failed_total`.
- **Um canal não avisa da própria falha.** Com dois caminhos (ou um
  "dead man's switch" externo, que avisa quando o `Watchdog` para de chegar),
  um denuncia a falha do outro.
- **Se um link dá acesso sem login, é uma senha** (webhooks, URLs pré-assinadas, tokens de bot).
- Possível evolução: um serviço externo de *dead man's switch* recebendo o
  `Watchdog`, para descobrir também quando o Alertmanager inteiro para.
