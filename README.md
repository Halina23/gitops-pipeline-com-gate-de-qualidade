# GitOps Pipeline com Gate de Qualidade por IA

Pipeline de infraestrutura on-premises (OpenTofu → Ansible → OpenBao → Argo CD) rodando localmente via k3s, com um diferencial: um **gate de qualidade de código com IA** (FastAPI + Gemini) que audita código automaticamente antes de qualquer deploy ser sincronizado pelo GitOps.

## Ideia do projeto

O projeto nasce de dois objetivos concretos:

1. **Portfólio técnico** — é a prova prática de uma análise de sizing/governança de infraestrutura já apresentada profissionalmente, mostrando a stack funcionando de ponta a ponta, provisionada e documentada do zero.
2. **Ferramenta de uso real** — o gate de IA automatiza uma auditoria de código e SEO que hoje é feita manualmente em um projeto de cliente. Ou seja, além de vitrine técnica, é algo que resolve um problema real do dia a dia.

A construção é feita **passo a passo**, com o porquê de cada decisão registrado (não é um tutorial seguido às cegas). O objetivo final: qualquer alteração de código enviada ao repositório passa por uma auditoria automática de IA antes do Argo CD sincronizar o deploy no cluster — um gate de qualidade que roda antes da entrega, não depois.

## Arquitetura

```
Dev push → Git → CI (GitHub Actions) → Gate de IA (FastAPI + Gemini) → OPA/Conftest → Argo CD → k3s
                                              ↑
                                         OpenBao (segredos)
```

- **OpenTofu**: provisiona a VM do cluster.
- **Ansible**: configura o SO e instala o k3s na VM.
- **k3s**: cluster Kubernetes single-node onde tudo roda.
- **OpenBao**: cofre de segredos (chaves de API, credenciais), acessado via auth Kubernetes.
- **Argo CD**: sincroniza o estado do cluster com o que está declarado neste repositório (GitOps).
- **Gate de IA**: serviço FastAPI que usa o Gemini para revisar código/PRs antes do deploy ser liberado.
- **OPA/Conftest**: validação de políticas complementar ao gate de IA.
- **GitHub Actions**: dispara o pipeline de CI a partir de cada push/PR.

## Stack e status

| Camada | Ferramenta | Status |
|---|---|---|
| Provisionamento | OpenTofu (VM via `null_resource` + `VBoxManage` direto) | ✅ Completo |
| Configuração | Ansible (rodando do WSL2) | ✅ Completo |
| Orquestração | k3s (single-node) | ✅ Completo, `Ready` |
| Segredos | OpenBao (KV v2 + auth Kubernetes configurados) | ✅ Completo |
| GitOps/CD | Argo CD | ✅ Instalado, `Application` do ai-gate com sync automático (`prune`+`selfHeal`) |
| Gate de IA | FastAPI + Gemini | ✅ Buildado, deployado e saudável (`/healthz` OK) |
| Política | OPA/Conftest | ✅ Políticas em `policy/kubernetes.rego`, rodando no CI |
| CI | GitHub Actions | ✅ `.github/workflows/quality-gate.yml`, runner self-hosted na própria VM do k3s |
| Observabilidade (AWS) | Prometheus, Grafana, Alertmanager (e-mail), Loki + Alloy (logs), Tempo + OpenTelemetry (traces) | ✅ Métricas, logs e traces ligados entre si no Grafana (log → trace → logs pelo `trace_id`) |

### Detalhes do que já está pronto

- **OpenTofu**: VM `gitops-k3s-node` criada a partir de Vagrant box (`bento/ubuntu-24.04`), rede dupla (hostonly `192.168.56.102` fixo + NAT para internet), 100% reproduzível via `tofu apply`.
- **Ansible**: usuário `halina` com chave SSH própria, SSH endurecido (sem root, sem senha), configuração de rede codificada nos playbooks.
- **k3s**: instalado e operacional, certificado TLS com SAN correto para acesso externo, `kubectl` funcional do WSL via `KUBECONFIG=~/.kube/config-gitops`.
- **OpenBao**: instalado via Helm chart oficial (repo `openbao/openbao`) no namespace `openbao`, inicializado e destravado (unseal com 3 de 5 chaves). Secrets engine KV v2 habilitado em `secret/`, auth method Kubernetes configurado, policy de leitura `app-read` e role `ai-gate` (vinculado à service account `ai-gate`/namespace `ai-gate`) criados. Segredo real do Gemini gravado em `secret/ai-gate/gemini`. Vault Agent Injector do próprio chart cuida da injeção em `/vault/secrets/gemini-api-key`.
- **Argo CD**: instalado via Helm chart oficial no namespace `argocd`, todos os pods rodando. `Application` `ai-gate` criada (`manifests/argocd/ai-gate-application.yaml`) com `syncPolicy.automated` (`prune: true`, `selfHeal: true`) — push em `manifests/ai-gate/` dispara deploy sozinho, e mudanças manuais no cluster são revertidas automaticamente.
- **Gate de IA (ai-gate)**: imagem buildada localmente na própria VM do k3s e importada pro containerd via `k3s ctr -n k8s.io images import` (**atenção**: sem o `-n k8s.io` a imagem vai pro namespace errado do containerd e o kubelet não a enxerga — dá `ErrImageNeverPull`). Deployment com `imagePullPolicy: Never`, 1 réplica, rodando no namespace `ai-gate`. Chamada real ao Gemini com retry/backoff (`tenacity`) pra absorver erros 503 transitórios de sobrecarga da API. Versão atual: `0.1.2`.
- **CI (GitHub Actions)**: workflow `.github/workflows/quality-gate.yml` roda em push/PR pra `master`, em um **runner self-hosted instalado na própria VM do k3s** (não há endpoint público pro ai-gate — sem isso, o runner hospedado na nuvem do GitHub não teria como chamá-lo). Dois jobs: `policy` (Conftest contra `manifests/*/*.yaml`) e `ai-audit` (calcula o diff de `apps/` e envia pro `/audit` real do ai-gate, reprovando o job se `passed: false`). O runner acessa o ai-gate direto pelo `ClusterIP` do Service — funciona sem port-forward porque, num cluster single-node, o próprio host já tem as regras de rede do `kube-proxy`. Runner registrado como serviço systemd (`~/actions-runner`, `sudo ./svc.sh status` pra checar).

## Ambiente de desenvolvimento

- Windows host + WSL2 (Ubuntu 24.04) como control node do Ansible + VirtualBox rodando a VM do cluster.
- Repositório: `D:\Projetos\gitops-ai-pipeline` (Windows) / `/mnt/d/Projetos/gitops-ai-pipeline` (WSL).

### Ligar/desligar a VM do cluster

```powershell
VBoxManage startvm gitops-k3s-node --type headless
VBoxManage controlvm gitops-k3s-node poweroff
```

> Evite manter duas VMs ligadas ao mesmo tempo (`gitops-k3s-node` + outra VM de desenvolvimento) — já causou lentidão por disputa de recursos.

### Segredos

Credenciais geradas (unseal keys do OpenBao, root token, senha do Argo CD) ficam em um arquivo `.env` na raiz do projeto, **fora do controle de versão** (`.gitignore`). Nunca commitar esse arquivo.

### Ambiente AWS (efêmero)

Ciclo completo com o Makefile (rode `make` para ver todos os alvos):

```bash
aws login --profile lab --remote   # se a sessão expirou
make aws-all                        # VM + bootstrap + k3s + Argo CD (pede "yes" no apply)
make aws-url                        # endereço do encurtador: https://<ip-com-traços>.sslip.io/
make aws-grafana                    # Grafana em http://localhost:3000
make aws-prometheus                 # Prometheus em http://localhost:9090
make aws-down                       # destrói tudo ao final
```

Se o SSH ou o `kubectl` pararem de responder no meio da sessão (o IP mudou), rode
`make aws-ip`: ele atualiza só as regras do firewall.

**HTTPS:** o encurtador responde em `https://<ip-com-traços>.sslip.io/` (o
[sslip.io](https://sslip.io) devolve o próprio IP para esse nome, sem precisar
comprar domínio). O cert-manager pede o certificado ao Let's Encrypt e renova
sozinho; quem entra por `http://` é redirecionado. Como o nome muda com o IP, o
pedido de certificado é criado pelo playbook `03-argocd`; emissor em
`tls_emissor` (`inventory/aws/group_vars`): `letsencrypt-staging` para testes,
`letsencrypt-producao` para um certificado válido nos navegadores.

**Desligamento automático:** a VM se encerra sozinha **4 horas depois do boot**
(variável `auto_desligar_horas`), mesmo que ninguém rode o `aws-down`. Um timer
do systemd, criado pelo cloud-init, desliga o sistema, e com
`instance_initiated_shutdown_behavior = "terminate"` a AWS apaga a VM e o disco.
Rede e firewall continuam no state (não custam nada) até o próximo `aws-down`.
Proteção criada depois do [incidente 007](docs/incidentes/007-ambiente-esquecido-ligado.md).

```bash
make aws-tempo       # quanto falta para a VM se encerrar
make aws-prorrogar   # recomeça a contagem: mais 4 h a partir de agora
```

**Alertas de custo** (permanentes, fora do ciclo efêmero): o budget
`alerta-gasto-zero` avisa se algo for cobrado além dos créditos, e o
`uso-dos-creditos` (código em `infra/opentofu/aws/bootstrap/budgets.tf`) avisa
quando o uso bruto passa de 50% e 100% de US$ 10 no mês, ou quando a previsão
indica que vai passar. O e-mail vem de `~/.config/gitops-lab/alertas.yml`.

Arquivos locais exigidos pelo playbook `03-argocd.yml`, **fora do Git**, em
`~/.config/gitops-lab/` (pasta com permissão `700`, arquivos com `600`):

| Arquivo | Conteúdo |
|---|---|
| `alertas.yml` | `email_remetente:` e `email_destinatario:` dos alertas |
| `gmail-app-password` | Senha de app do Gmail (16 letras), usada pelo Alertmanager para enviar os e-mails |
| `admin-cidrs.txt` (opcional) | Faixas de IP extras liberadas para SSH e para a API do Kubernetes, uma por linha. Útil quando a operadora alterna o IP. Sem ele, só o IP atual é liberado. |
| `openbao-aws.json` (gerado) | Chave de destravamento e token inicial do OpenBao, criados pelo playbook a cada ambiente (sobrescrito na próxima subida) |

**Segredos no OpenBao:** as senhas do banco e do admin do Grafana são geradas
aleatoriamente pelo Ansible a cada ambiente e gravadas no **OpenBao** (cofre de
segredos), junto com a configuração do Alertmanager (que leva a senha de app do
Gmail). O **External Secrets Operator** lê o cofre e cria os Secrets do
Kubernetes que os apps já usam; no Git ficam só os pedidos
([`manifests/segredos/`](manifests/segredos/)), sem nenhum valor. Cada namespace
tem a própria identidade e só lê o próprio caminho no cofre. O OpenBao sobe
selado; o playbook o inicializa e destrava. Se o pod dele reiniciar no meio da
sessão, rode `make aws-unseal`.

## Estrutura do repositório

```
infra/
  opentofu/
    virtualbox/ # provisionamento da VM local (VirtualBox, via PowerShell)
    aws/        # provisionamento na AWS (VPC, rede, EC2), ambiente efêmero
  ansible/      # configuração do SO e instalação do k3s
docs/
  decisoes/     # ADRs (registro de decisões de arquitetura)
  incidentes/   # postmortems de incidentes reais e simulações (game days)
apps/
  ai-gate/      # codigo do gate de IA (FastAPI + Gemini) e seu Dockerfile
manifests/
  ai-gate/      # Deployment/Service/Namespace/ServiceAccount do ai-gate
  argocd/       # Applications do Argo CD (aws/: as do ambiente AWS, app-of-apps)
  encurtador/   # encurtador de links: app, Postgres, migrations, dashboard, alertas (Kustomize)
  observabilidade/ # values dos charts: kube-prometheus-stack, Loki, Alloy
  tempo/        # Tempo (traces), com manifestos próprios
  cert-manager/ # emissores do Let's Encrypt (staging e produção)
  segredos/     # pedidos de segredo ao OpenBao (External Secrets), sem valores
policy/
  kubernetes.rego  # politicas Conftest/OPA que validam os manifests Kubernetes
.github/
  workflows/quality-gate.yml  # CI: conftest + auditoria de IA real
```

### Rodando as políticas do Conftest localmente

```bash
conftest test manifests/*/*.yaml -p policy
```

Valida boas práticas que o gate de IA não teria como pegar sozinho (ele revisa diffs de código, não o YAML final aplicado no cluster): resources.requests/limits definidos, readinessProbe/livenessProbe presentes, imagem com tag explícita (nunca `:latest`), e `metadata.namespace` definido em recursos namespaced. Isso é o mesmo comando que o job `policy` do CI roda automaticamente a cada push/PR.

### Publicar uma versão nova do encurtador

O CI do encurtador publica cada versão no GHCR com a tag `sha-<commit>`. Para
colocá-la no ar, troque **só** o `newTag` em
[`manifests/encurtador/kustomization.yaml`](manifests/encurtador/kustomization.yaml)
e faça o merge: o Kustomize aplica a mesma imagem no Deployment e no Job de
migrations, e o Argo CD sincroniza sozinho. Os arquivos `app.yaml` e
`migrate-job.yaml` têm só um marcador (`:definida-no-kustomization`).

Para ver o resultado final antes do merge: `kubectl kustomize manifests/encurtador`.

## Incidentes e simulações

Problemas reais encontrados no ambiente da AWS e falhas provocadas de propósito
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

## Notas e pendências conhecidas

Infraestrutura real tem incidentes. Esses são os problemas reais encontrados operando esse ambiente, com a causa raiz de cada um (quando identificada) — mantidos aqui como documentação, não escondidos.

- Hostname do node aparece como `vagrant`/`halina-virtualbox` em vez de algo mais descritivo (cosmético, não bloqueante).
- ~~Relógio interno da VM dessincronizado~~ — checado em 2026-09-09: `systemd-timesyncd` está ativo, habilitado no boot e o relógio sincronizado (`System clock synchronized: yes`). O problema observado na primeira sessão parece ter sido transitório (RTC desatualizado logo após ligar a VM, antes do primeiro sync via NTP).
- ~~Senha inicial do admin do Argo CD~~ — trocada em 2026-09-09: nova senha (bcrypt hash aplicado em `argocd-secret`), login verificado, e o secret `argocd-initial-admin-secret` apagado, como recomendado pela documentação oficial. Nova senha em `ARGOCD_ADMIN_PASSWORD` no `.env` local.
- ~~`argocd-applicationset-controller` em `CrashLoopBackOff`~~ — corrigido: faltava o CRD `applicationsets.argoproj.io` no cluster (só `applications` e `appprojects` existiam). Reaplicado a partir do manifest oficial da versão instalada (`v3.4.4`).
- O namespace `openbao` já sumiu do cluster uma vez sem explicação registrada (o cluster em si não foi recriado — nó com 52+ dias de uptime acumulado). OpenBao foi reinstalado do zero em 2026-08-26; novas chaves de unseal e root token foram geradas e estão no `.env` local.
- Helm e o CLI do Argo CD não vêm instalados na VM do k3s por padrão — foram baixados como binários avulsos em `~/.local/bin` (sem `apt`/root) durante a configuração do ai-gate.
- **OpenBao sela de novo toda vez que a VM é reiniciada** (comportamento normal do Shamir seal, não é bug). Quando isso acontecer: destravar com 3 das chaves no `.env` (`bao operator unseal`) e depois recriar o pod do `ai-gate` (`kubectl delete pod -n ai-gate -l app=ai-gate`) em vez de esperar o backoff do `vault-agent-init` expirar.
- **CoreDNS não relê `/etc/resolv.conf` em execução** — se a rede da VM mudar (ex.: troca de rede NAT do VirtualBox), o CoreDNS pode continuar apontando para um DNS upstream antigo e todo tráfego de saída dos pods (incluindo chamadas ao Gemini) passa a falhar com erro de resolução de nome. Sintoma: `httpx.ConnectError: Temporary failure in name resolution` nos logs do ai-gate. Fix: `kubectl delete pod -n kube-system -l k8s-app=kube-dns`.
- **Nomes de modelo do Gemini mudam com frequência** — `gemini-2.0-flash` foi descontinuado e teve que ser trocado por `gemini-3.6-flash` em `apps/ai-gate/app/config.py`. Se `/audit` retornar 500, checar os logs do pod por um `ClientError 404` antes de suspeitar de outra coisa.
- **A própria API do Gemini falha de forma transitória sob alta demanda** (`503 UNAVAILABLE`) — já aconteceu num run real do CI. Mitigado com retry/backoff em `gemini_client.py` (3 tentativas), mas se voltar a acontecer com mais frequência, considerar aumentar o número de tentativas.
- **O CI depende de um único runner self-hosted** rodando na própria VM do k3s (`~/actions-runner`, serviço systemd `actions.runner.Halina23-*`). Se a VM estiver desligada, nenhum push/PR consegue rodar o Quality Gate — os jobs ficam na fila do GitHub até o runner voltar a ficar online. É uma limitação aceita pelo desenho atual (ai-gate não tem endpoint público), não um bug.
- **O gate de IA pode reprovar mudanças corretas por causa da data de corte do conhecimento do modelo** — ex.: já reprovou uma correção real do próprio `GEMINI_MODEL` alegando que o novo model id "não existe", quando na verdade ele já tinha sido validado ao vivo. Uma reprovação do CI não deve ser tratada como automaticamente correta sem checar o motivo.
- **O auth Kubernetes do OpenBao também pode falhar com `403 permission denied`** (diferente do "Vault is sealed") se o `token_reviewer_jwt` tiver sido configurado com um valor estático capturado uma única vez (`@/var/run/secrets/.../token`) — esse token expira. Corrigido em 2026-09-09 reconfigurando `auth/kubernetes/config` **sem** o campo `token_reviewer_jwt`, deixando o OpenBao usar o token do próprio pod em tempo real a cada checagem. Não deve mais expirar.
- **A VM pode ficar sob `disk-pressure`**, o que taineta o node e trava novos pods em `Pending`/`ErrImageNeverPull` (o scheduler recusa agendar, e o `kubelet`/`crictl` pode até coletar imagens locais "não usadas" nesse meio tempo, exigindo reimportar). Sinais: `kubectl describe node` mostra taint `node.kubernetes.io/disk-pressure`. Principais consumidores de disco nessa VM: `/var/lib/snapd/snaps` (revisões antigas desabilitadas), kernels antigos não usados, cache do apt, imagens/volumes Docker órfãos. Ver limpeza feita em 2026-09-09.
- **Ao limpar pods travados (`Unknown`/`Completed`) via `kubectl delete pod --field-selector=...`, nunca combine dois `--field-selector` na mesma chamada** — kubectl usa só o último, não faz AND entre eles. Já causou a remoção acidental de pods saudáveis em `argocd`/`openbao`. Forma segura: listar `.status.phase` via `-o json` e filtrar no client (Python/jq) antes de deletar.
- **`docker image prune -a` não sabe que o k3s/containerd usa imagens locais importadas manualmente** — se uma imagem (ex.: `ai-gate:0.1.2`) não estiver associada a nenhum container do próprio Docker, ele a remove do cache local mesmo que esteja rodando no cluster via `k3s ctr` import. O pod já rodando não é afetado, mas reimportar de novo exige rebuildar a imagem em vez de só reimportar.
