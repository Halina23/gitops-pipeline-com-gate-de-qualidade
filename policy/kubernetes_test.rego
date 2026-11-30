package main

# Testes das políticas de memória (conftest verify -p policy; make test-politicas).
# Cada teste monta um manifesto mínimo e confere o que a política recusa.

container(limite, pedido) := {
	"name": "app",
	"image": "exemplo/app:1.0",
	"resources": {"limits": {"memory": limite}, "requests": {"memory": pedido}},
	"readinessProbe": {},
	"livenessProbe": {},
}

deployment(anotacoes, containers, iniciais) := {
	"kind": "Deployment",
	"metadata": {"name": "app", "namespace": "teste", "annotations": anotacoes},
	"spec": {"template": {"spec": {"containers": containers, "initContainers": iniciais}}},
}

encurtador_anotado := {"gitops-lab/memoria-minima": "128Mi"}

# Simulação 009: 40Mi num app que precisa de ~98Mi.
test_009_recusada if {
	some msg in deny with input as deployment(encurtador_anotado, [container("40Mi", "32Mi")], [])
	contains(msg, "abaixo do minimo de 128Mi")
}

# O manifesto atual do encurtador (256Mi) passa.
test_encurtador_atual_passa if {
	count(deny) == 0 with input as deployment(encurtador_anotado, [container("256Mi", "96Mi")], [])
}

# Exatamente no mínimo também passa.
test_no_minimo_passa if {
	count(deny) == 0 with input as deployment(encurtador_anotado, [container("128Mi", "96Mi")], [])
}

# Sem annotation, só vale o piso: 40Mi passa, 16Mi não.
test_sem_annotation_40mi_passa if {
	count(deny) == 0 with input as deployment({}, [container("40Mi", "32Mi")], [])
}

test_sem_annotation_abaixo_do_piso_recusada if {
	some msg in deny with input as deployment({}, [container("16Mi", "8Mi")], [])
	contains(msg, "abaixo do piso de 32Mi")
}

# O piso vale também para initContainers; o mínimo por app, não.
test_init_container_abaixo_do_piso_recusado if {
	some msg in deny with input as deployment({}, [container("256Mi", "96Mi")], [container("8Mi", "8Mi")])
	contains(msg, "abaixo do piso")
}

test_init_container_pequeno_nao_usa_minimo_do_app if {
	count(deny) == 0 with input as deployment(encurtador_anotado, [container("256Mi", "96Mi")], [container("64Mi", "16Mi")])
}

# Unidades diferentes: 1Gi > 128Mi passa; 100M (decimal, ~95Mi) < 128Mi é recusado.
test_unidade_gi_passa if {
	count(deny) == 0 with input as deployment(encurtador_anotado, [container("1Gi", "96Mi")], [])
}

test_unidade_decimal_abaixo_recusada if {
	some msg in deny with input as deployment(encurtador_anotado, [container("100M", "64Mi")], [])
	contains(msg, "abaixo do minimo")
}

# Request maior que o limite.
test_request_maior_que_limite_recusado if {
	some msg in deny with input as deployment({}, [container("128Mi", "256Mi")], [])
	contains(msg, "maior que limits.memory")
}

# StatefulSet também é conferido.
test_statefulset_abaixo_do_piso_recusado if {
	sts := object.union(deployment({}, [container("16Mi", "8Mi")], []), {"kind": "StatefulSet"})
	some msg in deny with input as sts
	contains(msg, "StatefulSet")
}
