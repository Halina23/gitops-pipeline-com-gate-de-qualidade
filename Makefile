# Atalhos da plataforma. Rode "make" para ver a lista.
.DEFAULT_GOAL := help
.PHONY: help test-alertas test-imagens test-politicas aws-check aws-up aws-ip aws-inventory aws-bootstrap aws-k3s aws-argocd aws-url aws-argocd-ui aws-grafana aws-prometheus aws-unseal aws-all aws-ssh aws-tempo aws-prorrogar aws-nodes aws-status aws-down

export AWS_PROFILE ?= lab

TOFU_AWS   := infra/opentofu/aws
ANSIBLE    := infra/ansible
INV_AWS    := inventory/aws/hosts.ini
SSH_KEY    := ~/.ssh/id_ed25519_aws_lab
SSH_OPTS   := -i $(SSH_KEY) -o UserKnownHostsFile=~/.ssh/known_hosts_aws_lab -o StrictHostKeyChecking=accept-new
KUBECONFIG_AWS := ~/.kube/config-aws
# Chave de destravamento e token inicial do OpenBao (gerados pelo playbook 03-argocd).
OPENBAO_CRED := $(HOME)/.config/gitops-lab/openbao-aws.json

# Faixas de IP extras liberadas no firewall (arquivo local, fora do Git; uma por linha).
# O script converte o arquivo numa lista JSON para a variável admin_cidrs_extras do OpenTofu.
ADMIN_CIDRS_FILE := $(HOME)/.config/gitops-lab/admin-cidrs.txt
export TF_VAR_admin_cidrs_extras := $(shell $(ANSIBLE)/scripts/cidrs-para-json.sh $(ADMIN_CIDRS_FILE))

help: ## Mostra esta ajuda
	@grep -E '^[a-zA-Z0-9_-]+:.*## ' $(MAKEFILE_LIST) | awk 'BEGIN {FS = ":.*## "}; {printf "  %-14s %s\n", $$1, $$2}'

# --- Testes locais (não precisam da AWS) ---

# Imagem do Prometheus só para usar o promtool (versão fixa).
PROMETHEUS_IMG := prom/prometheus:v3.16.0
TESTE_ALERTAS  := tests/alertas

# O promtool não lê o PrometheusRule (formato do Kubernetes): extrai o "spec" de
# cada um para um arquivo temporário de regras, confere a sintaxe e roda os testes.
EXTRAI_REGRAS := python3 -c 'import sys,yaml; yaml.safe_dump(yaml.safe_load(open(sys.argv[1]))["spec"], open(sys.argv[2],"w"), allow_unicode=True, sort_keys=False)'
PROMTOOL      := docker run --rm -v "$(CURDIR)/$(TESTE_ALERTAS)":/testes -w /testes --entrypoint promtool $(PROMETHEUS_IMG)

test-alertas: ## Testa as regras de alerta (encurtador e Argo CD) com o promtool (Docker)
	@$(EXTRAI_REGRAS) manifests/encurtador/alertas.yaml $(TESTE_ALERTAS)/regras-encurtador.yaml
	@$(EXTRAI_REGRAS) manifests/argocd-monitoramento/alertas.yaml $(TESTE_ALERTAS)/regras-argocd.yaml
	$(PROMTOOL) check rules regras-encurtador.yaml regras-argocd.yaml
	$(PROMTOOL) test rules encurtador-test.yaml argocd-test.yaml
	@rm -f $(TESTE_ALERTAS)/regras-*.yaml

test-imagens: ## Confere se as imagens dos manifestos existem no registry (kubectl + docker)
	scripts/conferir-imagens.sh

# Mesmas checagens do Quality Gate (CI), mais os testes das próprias políticas.
CONFTEST_IMG := openpolicyagent/conftest:v0.71.1

test-politicas: ## Testa as políticas do Conftest e aplica nos manifestos (Docker)
	docker run --rm -v "$(CURDIR)":/w -w /w $(CONFTEST_IMG) verify -p policy
	docker run --rm -v "$(CURDIR)":/w -w /w $(CONFTEST_IMG) test manifests/*/*.yaml -p policy

# --- AWS (ambiente efêmero) ---

aws-check: ## Confere o login da AWS (se expirou: aws login --profile lab --remote)
	@aws sts get-caller-identity --query Arn --output text

aws-up: aws-check ## Cria rede e VM na AWS (mostra o plano e pede "yes")
	tofu -chdir=$(TOFU_AWS) apply

# Apply direcionado (-target): só as regras de SSH e da API do Kubernetes mudam.
aws-ip: aws-check ## Atualiza o firewall com o seu IP atual (use se o SSH ou o kubectl pararem)
	tofu -chdir=$(TOFU_AWS) apply -auto-approve \
		-target=aws_vpc_security_group_ingress_rule.ssh_admin \
		-target=aws_vpc_security_group_ingress_rule.k8s_api_admin
	@echo "Faixas liberadas: $$(tofu -chdir=$(TOFU_AWS) output -json admin_cidrs)"

aws-inventory: ## Gera o inventário do Ansible com o IP da VM
	$(ANSIBLE)/scripts/gerar-inventario-aws.sh

aws-bootstrap: aws-inventory ## Cria o usuário definitivo e endurece o SSH
	@IP=$$(tofu -chdir=$(TOFU_AWS) output -raw public_ip); \
	echo "Esperando o SSH da VM..."; \
	for i in $$(seq 1 24); do ssh $(SSH_OPTS) -o ConnectTimeout=5 -o BatchMode=yes ubuntu@$$IP true 2>/dev/null && break; sleep 5; done
	cd $(ANSIBLE) && ansible-playbook -i $(INV_AWS) playbooks/01-bootstrap.yml

aws-k3s: ## Instala o k3s e traz o kubeconfig para ~/.kube/config-aws
	cd $(ANSIBLE) && ansible-playbook -i $(INV_AWS) playbooks/02-k3s-install.yml

aws-argocd: ## Instala o Argo CD e inicia o GitOps (deploy do encurtador)
	cd $(ANSIBLE) && ansible-playbook -i $(INV_AWS) playbooks/03-argocd.yml

aws-all: aws-up aws-bootstrap aws-k3s aws-argocd aws-nodes ## Tudo: VM + bootstrap + k3s + Argo CD

aws-url: ## Mostra o endereço público do encurtador (HTTPS via sslip.io)
	@echo "https://$$(tofu -chdir=$(TOFU_AWS) output -raw public_ip | tr . -).sslip.io/"

aws-argocd-ui: ## Abre o painel do Argo CD em https://localhost:8080 (Ctrl+C encerra)
	@echo "Usuário: admin | Senha: $$(KUBECONFIG=$(KUBECONFIG_AWS) kubectl -n argocd get secret argocd-initial-admin-secret -o jsonpath='{.data.password}' | base64 -d)"
	KUBECONFIG=$(KUBECONFIG_AWS) kubectl -n argocd port-forward svc/argocd-server 8080:443

aws-ssh: ## Entra na VM como halina
	ssh $(SSH_OPTS) halina@$$(tofu -chdir=$(TOFU_AWS) output -raw public_ip)

# Desligamento automático (incidente 007): a VM se encerra sozinha depois de
# auto_desligar_horas (padrão 4). O timer roda dentro da própria VM.
aws-tempo: ## Mostra quanto falta para a VM se encerrar sozinha
	@ssh $(SSH_OPTS) halina@$$(tofu -chdir=$(TOFU_AWS) output -raw public_ip) \
		systemctl list-timers auto-desligar.timer --no-pager

aws-prorrogar: ## Recomeça a contagem do desligamento automático (mais 4 h a partir de agora)
	@ssh $(SSH_OPTS) halina@$$(tofu -chdir=$(TOFU_AWS) output -raw public_ip) \
		'sudo systemctl restart auto-desligar.timer && systemctl list-timers auto-desligar.timer --no-pager'

aws-nodes: ## Mostra os nós e os pods do cluster
	KUBECONFIG=$(KUBECONFIG_AWS) kubectl get nodes -o wide
	KUBECONFIG=$(KUBECONFIG_AWS) kubectl get pods -A

aws-grafana: ## Abre o Grafana em http://localhost:3000 (Ctrl+C encerra)
	@echo "Usuário: admin | Senha: $$(KUBECONFIG=$(KUBECONFIG_AWS) kubectl -n observabilidade get secret grafana-admin -o jsonpath='{.data.admin-password}' | base64 -d)"
	KUBECONFIG=$(KUBECONFIG_AWS) kubectl -n observabilidade port-forward svc/monitoramento-grafana 3000:80

aws-prometheus: ## Abre o Prometheus em http://localhost:9090 (sem login; Ctrl+C encerra)
	KUBECONFIG=$(KUBECONFIG_AWS) kubectl -n observabilidade port-forward svc/monitoramento-prometheus 9090:9090

# Se o pod do OpenBao reiniciar, ele volta selado e o ESO para de atualizar os
# Secrets. A chave vai pela entrada padrão, sem aparecer na linha de comando.
aws-unseal: ## Destrava o OpenBao (use se o pod dele reiniciar)
	@python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["unseal_keys_b64"][0])' $(OPENBAO_CRED) | \
		KUBECONFIG=$(KUBECONFIG_AWS) kubectl -n openbao exec -i openbao-0 -- \
		sh -c 'read -r k; bao operator unseal "$$k" >/dev/null; bao status | grep -E "Initialized|Sealed"'

aws-status: ## Mostra o que existe na AWS agora (o que está custando)
	@# Falha com mensagem clara se não conseguir consultar (ex.: login expirado),
	@# em vez de exibir 0 e dar a falsa impressão de que nada está ligado.
	@ESTADO=$$(tofu -chdir=$(TOFU_AWS) state list 2>/dev/null) || { echo "ERRO: não consegui ler o state. Login expirado? Rode: aws login --profile lab --remote"; exit 1; }; \
	echo "Recursos no state: $$(printf '%s\n' "$$ESTADO" | grep -v '^data\.' | grep -c .)"
	@INST=$$(aws ec2 describe-instances --filters Name=tag:Project,Values=gitops-pipeline Name=instance-state-name,Values=pending,running,stopping,stopped --query 'length(Reservations[].Instances[])' --output text 2>/dev/null) || { echo "ERRO: não consegui consultar a AWS. Login expirado? Rode: aws login --profile lab --remote"; exit 1; }; \
	echo "Instâncias ligadas: $$INST"

aws-down: aws-check ## Destrói tudo na AWS (mostra a lista e pede "yes")
	tofu -chdir=$(TOFU_AWS) destroy
	@$(MAKE) --no-print-directory aws-status
