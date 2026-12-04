# Plataforma GitOps na AWS

Plataforma Kubernetes **efêmera** na AWS, criada do zero com código e operada por
GitOps. Ela roda o [encurtador de links](https://github.com/Halina23/encurtador-links)
(FastAPI + PostgreSQL) com HTTPS, observabilidade completa (métricas, logs, traces e
alertas por Discord ou e-mail) e segredos num cofre. Sobe inteira em cerca de 10 minutos e é
destruída ao fim de cada sessão.

**Fluxo:** OpenTofu cria a rede e a VM → Ansible configura o sistema e instala o k3s
e o Argo CD → o Argo CD instala todo o resto a partir deste repositório.

## Destaques

- **Tudo como código, nada à mão:** rede, VM, cluster, aplicações, dashboards,
  alertas e até os budgets de custo estão no Git. Um `make aws-all` recria tudo.
- **GitOps de verdade:** 11 Applications do Argo CD no padrão *app-of-apps*, com
  sync automático, *self-heal* e ordem de instalação por ondas e hooks.
- **Observabilidade ligada de ponta a ponta:** Prometheus, Grafana, Loki e Tempo.
  Um log tem o `trace_id` que abre o trace da requisição, e do trace se volta aos
  logs. Alertas do Alertmanager chegam pelo Discord (e por e-mail, se configurado).
- **HTTPS sem comprar domínio:** cert-manager + Let's Encrypt + sslip.io, com
  certificado renovado sozinho e redirecionamento de HTTP.
- **Segredos num cofre:** OpenBao + External Secrets Operator. No Git ficam só os
  pedidos; cada namespace lê apenas o próprio caminho. Uma senha trocada no cofre
  chega ao Kubernetes sozinha (15 s no teste).
- **Custo sob controle:** a VM se encerra sozinha 4 horas depois de ligar, e dois
  budgets avisam por e-mail sobre cobrança real e sobre consumo dos créditos.
- **Problemas reais documentados:** 11 incidentes e simulações em formato de
  postmortem sem culpados, com causa raiz, prevenção e [evidências](docs/evidencias.md).

## Arquitetura

```
                    ┌────────────────────────── VM EC2 (k3s) ──────────────────────────┐
 navegador ─https─► │ Traefik ─► encurtador ─► PostgreSQL                               │
                    │    ▲           │ métricas (:9000), logs (stdout), traces (OTLP)   │
                    │ cert-manager   ▼                                                  │
                    │ (Let's       Prometheus · Loki ◄─ Alloy ─► Tempo                  │
                    │  Encrypt)          └──────── Grafana ────────┘   Alertmanager ─► Discord
                    │                                                                   │
                    │ OpenBao ─► External Secrets ─► Secrets dos apps                   │
                    │ Argo CD ◄── este repositório (manifests/)                         │
                    └───────────────────────────────────────────────────────────────────┘
       ▲ OpenTofu (VPC, firewall, EC2)          ▲ Ansible (SO, k3s, Argo CD, cofre, certificado)
```

O encurtador tem repositório próprio: o CI dele testa, verifica vulnerabilidades
(Trivy) e publica a imagem no GHCR. Este repositório decide **qual** imagem roda
(uma linha em `manifests/encurtador/kustomization.yaml`), e o Argo CD aplica.

## Stack

| Camada | Ferramenta | O que faz aqui |
|---|---|---|
| Infraestrutura | **OpenTofu** (AWS) | VPC, sub-rede pública, firewall, EC2 `m7i-flex.large`, state no S3 com trava |
| Configuração | **Ansible** | Usuário e SSH endurecidos, k3s, Argo CD, cofre e pedido de certificado |
| Orquestração | **k3s** | Kubernetes single-node, com Traefik como Ingress |
| GitOps | **Argo CD** + **Kustomize** | App-of-apps, sync automático, imagem do encurtador definida num lugar só |
| Métricas e alertas | **Prometheus**, **Grafana**, **Alertmanager** | Método RED, dashboard como código, alertas pelo Discord ou por e-mail (Gmail) |
| Logs | **Loki** + **Alloy** | Logs JSON de todos os pods, com `request_id` e `trace_id` |
| Traces | **Tempo** + **OpenTelemetry** | Um span por requisição e por consulta ao banco |
| HTTPS | **cert-manager** + **Let's Encrypt** + **sslip.io** | Certificado válido para `<ip>.sslip.io`, renovado sozinho |
| Segredos | **OpenBao** + **External Secrets Operator** | Cofre como fonte única; Secrets criados a partir dele |
| Validação | **Conftest** (OPA) + **kubeconform** | Políticas de boas práticas nos manifestos |
| Teste de carga | **k6** | Roteiros no repositório do encurtador |

## Segurança

- **Nenhum segredo no Git.** Senhas geradas a cada ambiente e guardadas no OpenBao;
  o webhook do Discord, os e-mails e a senha de app do Gmail ficam em arquivos locais
  (`~/.config/gitops-lab/`).
- **Menor privilégio:** cada namespace tem uma identidade e uma política que lê só
  o próprio caminho no cofre (acesso cruzado testado e negado).
- **Rede:** SSH e API do Kubernetes liberados só para os IPs de administração;
  internet só nas portas 80 e 443. Métricas numa porta separada, fora do Ingress.
- **VM:** IMDSv2 obrigatório, disco criptografado, SSH só por chave, sem root.
- **Containers:** encurtador, migrations e Tempo rodam sem root e sem escalada de
  privilégio (o Postgres segue o padrão da imagem oficial: inicia como root e passa
  para o usuário `postgres`). Imagens sempre com versão explícita, nunca `:latest`:
  o encurtador fixado pelo commit (`sha-…`) e o Tempo pelo digest.
- **Comandos sensíveis:** chave e token do cofre passam pela entrada padrão, nunca
  pela linha de comando; `no_log` no Ansible.

## Incidentes e simulações

Problemas reais encontrados operando a plataforma e falhas provocadas de propósito
(*game days*), documentados como postmortems sem culpados em
[`docs/incidentes/`](docs/incidentes/).

| # | Tipo | O que aconteceu | Causa raiz |
|---|---|---|---|
| [001](docs/incidentes/001-deploy-travado-nas-migrations.md) | Real | Deploy travado: Job de migrations em `Init:0/1` | `pg_isready` sem `-U` rodando com UID inexistente na imagem do Postgres; hook travando o sync do Argo CD |
| [002](docs/incidentes/002-ssh-timeout-ip-mudou.md) | Real | Ansible com SSH em timeout no meio do provisionamento | IP público da administração mudou; security group liberava o anterior |
| [003](docs/incidentes/003-instancia-recusada-plano-gratuito.md) | Real | EC2 recusada no `tofu apply` | Plano gratuito só aceita tipos elegíveis; o dry-run não detecta |
| [004](docs/incidentes/004-simulacao-banco-inacessivel.md) | Simulação | Banco inacessível via NetworkPolicy | Readiness tirou o pod do tráfego sem reinícios; recuperação automática em < 10 s |
| [005](docs/incidentes/005-simulacao-alerta-por-email.md) | Simulação | Alerta de ponta a ponta: banco inacessível → e-mail | E-mail de alerta em ~2 min 20 s e de resolução após a recuperação; 0 falhas de envio |
| [006](docs/incidentes/006-teste-de-carga-limite-de-cpu.md) | Simulação | Teste de carga com k6 (até 150 usuários) | Pod saturou em ~113 req/s pelo `limits.cpu` de 500m (47% de throttling); latência subiu, 0 falhas |
| [007](docs/incidentes/007-ambiente-esquecido-ligado.md) | Real | Ambiente efêmero ficou ~42 h ligado sem uso | Sessão interrompida pulou o `destroy`; o budget exclui créditos e nada desliga sozinho |
| [008](docs/incidentes/008-simulacao-tag-de-imagem-inexistente.md) | Simulação | Deploy com tag de imagem inexistente + rollback por `git revert` | Sync waves mantiveram o site no ar; falha silenciosa (nenhum alerta) e o revert só destravou após encerrar a operação antiga do Argo CD |
| [009](docs/incidentes/009-simulacao-self-heal-e-falta-de-memoria.md) | Simulação | Self-heal + limite de memória abaixo do uso real | Self-heal em ~1 s; OOM registrado como `Error` 137 (só o `dmesg` confirmou); alertas dispararam mas foram para o receiver `nulo` (0 e-mails) |
| [010](docs/incidentes/010-canal-de-email-dos-alertas-quebrado.md) | Real | Canal de e-mail dos alertas quebrado sem ninguém saber | Senha de app revogada pelo Google; com um canal só, nada avisava da falha. Corrigido com o Discord como canal de avisos e regras novas de pod e deploy travados (testadas com o promtool) |
| [011](docs/incidentes/011-logs-perdidos-limite-de-inotify.md) | Real | Logs perdidos no Loki: `failed to create fsnotify watcher` | Limite de inotify do Ubuntu (128) pequeno para ~33 pods com logs acompanhados; o erro chegava disfarçado de log do app. Corrigido no playbook do k3s (45 erros em 10 min → 0) |

Saídas reais dos testes, trechos dos logs das simulações e prints estão em
[`docs/evidencias.md`](docs/evidencias.md).

As decisões de arquitetura estão em [`docs/decisoes/`](docs/decisoes/).

## Como rodar

Pré-requisitos: conta AWS com o perfil `lab` no AWS CLI, OpenTofu, Ansible,
`kubectl` e os arquivos locais da tabela abaixo. Rode `make` para ver todos os atalhos.

```bash
aws login --profile lab --remote   # se a sessão expirou
make aws-all                        # VM + bootstrap + k3s + Argo CD (pede "yes" no apply)
make aws-url                        # endereço do encurtador: https://<ip-com-traços>.sslip.io/
make aws-grafana                    # Grafana em http://localhost:3000 (mostra a senha)
make aws-prometheus                 # Prometheus em http://localhost:9090
make aws-argocd-ui                  # Argo CD em https://localhost:8080 (mostra a senha)
make aws-down                       # destrói tudo ao final
```

Se o SSH ou o `kubectl` pararem de responder no meio da sessão (o IP mudou), rode
`make aws-ip`: ele atualiza só as regras do firewall.

As regras de alerta (do encurtador e do próprio Argo CD) têm testes de unidade
(`tests/alertas/`), que rodam sem a AWS: `make test-alertas` (usa o `promtool`
numa imagem Docker).

Antes do merge, o workflow `Imagens` (runner do GitHub) confere se toda imagem
usada nos manifestos existe no registry, com a tag real montada pelo Kustomize.
Para rodar localmente: `make test-imagens`.

As políticas do Conftest (`policy/`) também têm testes, e rodam junto com as
checagens do Quality Gate: `make test-politicas`. Elas exigem limites de memória
acima de um piso (32Mi) e, onde o app declara o uso medido na annotation
`gitops-lab/memoria-minima`, acima desse mínimo.

### Arquivos locais (fora do Git)

Em `~/.config/gitops-lab/` (pasta com permissão `700`, arquivos com `600`):

| Arquivo | Conteúdo |
|---|---|
| `discord-webhook` | URL do webhook de um canal do Discord, onde o Alertmanager posta os alertas. É uma credencial: não colar em chat nem em print |
| `alertas.yml` | `email_remetente:` e `email_destinatario:` dos alertas por e-mail |
| `gmail-app-password` | Senha de app do Gmail (16 letras), usada pelo Alertmanager para enviar os e-mails |

Precisa existir ao menos um canal: o `discord-webhook`, ou o `gmail-app-password`
junto com o `alertas.yml`. Cada canal só é ligado se o arquivo existir e não estiver
vazio, então dá para ligar ou desligar um canal sem mudar o Git.
| `admin-cidrs.txt` (opcional) | Faixas de IP extras liberadas para SSH e para a API do Kubernetes, uma por linha. Útil quando a operadora alterna o IP. Sem ele, só o IP atual é liberado. |
| `openbao-aws.json` (gerado) | Chave de destravamento e token inicial do OpenBao, criados pelo playbook a cada ambiente (sobrescrito na próxima subida) |

### HTTPS

O encurtador responde em `https://<ip-com-traços>.sslip.io/` (o
[sslip.io](https://sslip.io) devolve o próprio IP para esse nome, sem precisar
comprar domínio). O cert-manager pede o certificado ao Let's Encrypt e renova
sozinho; quem entra por `http://` é redirecionado. Como o nome muda com o IP, o
pedido de certificado é criado pelo playbook `03-argocd`; emissor em
`tls_emissor` (`inventory/aws/group_vars`): `letsencrypt-producao` (padrão) ou
`letsencrypt-staging` para testes.

### Segredos no OpenBao

As senhas do banco e do admin do Grafana são geradas aleatoriamente pelo Ansible a
cada ambiente e gravadas no **OpenBao**, junto com a configuração do Alertmanager
(que leva a senha de app do Gmail). O **External Secrets Operator** lê o cofre e
cria os Secrets do Kubernetes que os apps já usam; no Git ficam só os pedidos
([`manifests/segredos/`](manifests/segredos/)), sem nenhum valor. O OpenBao sobe
selado e o playbook o inicializa e destrava. Se o pod dele reiniciar no meio da
sessão, rode `make aws-unseal`.

### Custos e proteções

- **Desligamento automático:** a VM se encerra sozinha **4 horas depois do boot**
  (variável `auto_desligar_horas`), mesmo que ninguém rode o `aws-down`. Um timer
  do systemd, criado pelo cloud-init, desliga o sistema, e com
  `instance_initiated_shutdown_behavior = "terminate"` a AWS apaga a VM e o disco.
  `make aws-tempo` mostra quanto falta; `make aws-prorrogar` recomeça a contagem.
  Proteção criada depois do [incidente 007](docs/incidentes/007-ambiente-esquecido-ligado.md).
- **Alertas de custo** (permanentes, fora do ciclo efêmero): o budget
  `alerta-gasto-zero` avisa se algo for cobrado além dos créditos, e o
  `uso-dos-creditos` ([`budgets.tf`](infra/opentofu/aws/bootstrap/budgets.tf)) avisa
  quando o uso bruto passa de 50% e 100% de US$ 10 no mês, ou quando a previsão
  indica que vai passar.
- **Custo real:** uma sessão de 1 a 2 horas custa centavos dos créditos da conta.

### Publicar uma versão nova do encurtador

O CI do encurtador publica cada versão no GHCR com a tag `sha-<commit>`. Para
colocá-la no ar, troque **só** o `newTag` em
[`manifests/encurtador/kustomization.yaml`](manifests/encurtador/kustomization.yaml)
e faça o merge: o Kustomize aplica a mesma imagem no Deployment e no Job de
migrations, e o Argo CD sincroniza sozinho. Para ver o resultado final antes do
merge: `kubectl kustomize manifests/encurtador`.

### Validação local dos manifestos

```bash
conftest test manifests/*/*.yaml -p policy
```

As políticas exigem `resources.requests`/`limits`, `readinessProbe` e
`livenessProbe`, imagem com versão explícita (nunca `:latest`) e `metadata.namespace`
em recursos de namespace.

## Estrutura do repositório

```
infra/
  opentofu/
    aws/          # rede, firewall e EC2 (ambiente efêmero); bootstrap/: bucket do state e budgets
    virtualbox/   # VM local (origem do projeto)
  ansible/        # bootstrap da VM, k3s, Argo CD, OpenBao e pedido de certificado
manifests/
  argocd/aws/     # Applications do ambiente AWS (app-of-apps)
  argocd-monitoramento/ # métricas e alertas do próprio Argo CD (sync travado, app degradado)
  encurtador/     # app, Postgres, migrations, dashboard, alertas, HTTPS (Kustomize)
  observabilidade/ # values dos charts: kube-prometheus-stack, Loki, Alloy
  tempo/          # Tempo (traces), com manifestos próprios
  cert-manager/   # emissores do Let's Encrypt (staging e produção)
  segredos/       # pedidos de segredo ao OpenBao (External Secrets), sem valores
  ai-gate/        # gate de IA (ambiente VirtualBox)
policy/           # políticas Conftest/OPA
scripts/          # checagens usadas no CI (ex.: imagens existem no registry)
tests/alertas/    # testes de unidade das regras de alerta (promtool)
docs/
  decisoes/       # ADRs
  incidentes/     # postmortems e game days
  ambiente-virtualbox.md
apps/ai-gate/     # código do gate de IA (FastAPI + Gemini)
```

## Origem do projeto e limitações

O projeto começou como um pipeline on-premises numa VM do VirtualBox, com um
**gate de qualidade de código por IA** (FastAPI + Gemini) auditando os diffs antes
do deploy. Esse ambiente e seus problemas conhecidos estão registrados em
[`docs/ambiente-virtualbox.md`](docs/ambiente-virtualbox.md).

- **O CI deste repositório** roda no runner do GitHub: políticas do Conftest
  (com os testes das próprias políticas), testes das regras de alerta (promtool) e
  a checagem das imagens no registry. Só a auditoria de IA depende da VM (o serviço
  `ai-gate` roda dentro do cluster dela, com um runner self-hosted): ela aparece
  como *skipped* e só roda com a variável `AI_GATE_HABILITADO=true` no repositório.
- **Single-node e efêmero por decisão:** sem alta disponibilidade e sem dados
  persistentes entre sessões. É um laboratório para demonstrar a operação de ponta
  a ponta com custo quase zero ([ADR 0001](docs/decisoes/0001-provisionamento-na-aws-como-ambiente-efemero.md)).
