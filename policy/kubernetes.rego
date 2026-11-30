package main

# Validação de política complementar ao gate de IA: aqui checamos práticas
# básicas de manifesto Kubernetes que o gate de IA (revisão de código/diff)
# não teria como pegar, já que ele não tem visão do estado final do YAML.

deny contains msg if {
	input.kind == "Deployment"
	container := input.spec.template.spec.containers[_]
	not container.resources.limits
	msg := sprintf("Deployment '%s' container '%s' nao define resources.limits", [input.metadata.name, container.name])
}

deny contains msg if {
	input.kind == "Deployment"
	container := input.spec.template.spec.containers[_]
	not container.resources.requests
	msg := sprintf("Deployment '%s' container '%s' nao define resources.requests", [input.metadata.name, container.name])
}

deny contains msg if {
	input.kind == "Deployment"
	container := input.spec.template.spec.containers[_]
	not container.readinessProbe
	msg := sprintf("Deployment '%s' container '%s' nao define readinessProbe", [input.metadata.name, container.name])
}

deny contains msg if {
	input.kind == "Deployment"
	container := input.spec.template.spec.containers[_]
	not container.livenessProbe
	msg := sprintf("Deployment '%s' container '%s' nao define livenessProbe", [input.metadata.name, container.name])
}

deny contains msg if {
	input.kind == "Deployment"
	container := input.spec.template.spec.containers[_]
	endswith(container.image, ":latest")
	msg := sprintf("Deployment '%s' container '%s' usa a tag ':latest' (fixe uma versao)", [input.metadata.name, container.name])
}

deny contains msg if {
	input.kind == "Deployment"
	container := input.spec.template.spec.containers[_]
	not contains(container.image, ":")
	msg := sprintf("Deployment '%s' container '%s' nao especifica uma tag de imagem", [input.metadata.name, container.name])
}

deny contains msg if {
	namespaced_kinds := {"Deployment", "Service", "ServiceAccount"}
	namespaced_kinds[input.kind]
	not input.metadata.namespace
	msg := sprintf("%s '%s' nao define metadata.namespace", [input.kind, input.metadata.name])
}

# --- Memória (depois da simulação 009) ---
# A 009 mostrou que só exigir que o limite exista não basta: um limite de 40Mi
# passou pelo gate e o pod do encurtador (que usa ~98Mi) morreu ao iniciar.

cargas := {"Deployment", "StatefulSet", "Job"}

# Todos os containers de uma carga, inclusive os initContainers.
containers_da_carga contains c if {
	cargas[input.kind]
	c := input.spec.template.spec.containers[_]
}

containers_da_carga contains c if {
	cargas[input.kind]
	c := input.spec.template.spec.initContainers[_]
}

# Piso para qualquer container: pega erros grosseiros (ex.: "4Mi" no lugar de "40Mi").
piso_memoria := "32Mi"

deny contains msg if {
	c := containers_da_carga[_]
	limite := c.resources.limits.memory
	units.parse_bytes(limite) < units.parse_bytes(piso_memoria)
	msg := sprintf("%s '%s' container '%s': limite de memoria %s abaixo do piso de %s", [input.kind, input.metadata.name, c.name, limite, piso_memoria])
}

# Mínimo por app, medido e declarado na annotation gitops-lab/memoria-minima.
# Vale para os containers principais (initContainers costumam precisar de menos).
deny contains msg if {
	cargas[input.kind]
	minimo := input.metadata.annotations["gitops-lab/memoria-minima"]
	c := input.spec.template.spec.containers[_]
	limite := c.resources.limits.memory
	units.parse_bytes(limite) < units.parse_bytes(minimo)
	msg := sprintf("%s '%s' container '%s': limite de memoria %s abaixo do minimo de %s medido para este app (annotation gitops-lab/memoria-minima)", [input.kind, input.metadata.name, c.name, limite, minimo])
}

# O Kubernetes recusa request maior que o limite; aqui o erro aparece já no PR.
deny contains msg if {
	c := containers_da_carga[_]
	pedido := c.resources.requests.memory
	limite := c.resources.limits.memory
	units.parse_bytes(pedido) > units.parse_bytes(limite)
	msg := sprintf("%s '%s' container '%s': requests.memory %s maior que limits.memory %s", [input.kind, input.metadata.name, c.name, pedido, limite])
}
