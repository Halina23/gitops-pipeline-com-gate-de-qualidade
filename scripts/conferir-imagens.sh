#!/usr/bin/env bash
# Confere se todas as imagens usadas nos manifestos existem no registry.
# Origem: simulação 008 (docs/incidentes/008-*.md), em que um erro de digitação
# na tag passou por todas as checagens e só falhou dentro do cluster.
#
# Monta os manifestos como o Argo CD monta: pastas com kustomization.yaml passam
# pelo Kustomize (para pegar a tag real, não o placeholder); as outras são lidas
# como estão. Os values dos charts Helm ficam de fora (as imagens vêm dos charts).
#
# Uso: scripts/conferir-imagens.sh   (precisa de kubectl e docker; sem login)
set -euo pipefail

# Imagens locais, que não estão em nenhum registry (importadas direto no k3s do
# ambiente VirtualBox). Uma por linha, comparadas pelo nome inteiro.
IGNORAR=(
  "ai-gate:0.1.2"
)

cd "$(dirname "$0")/.."

manifestos() {
  for pasta in manifests/*/; do
    if [ -f "$pasta/kustomization.yaml" ]; then
      kubectl kustomize "$pasta"
    else
      for f in "$pasta"*.yaml; do
        case "$f" in *values-*.yaml) continue ;; esac
        cat "$f"; echo
      done
    fi
  done
}

mapfile -t imagens < <(manifestos | sed -n 's/^[[:space:]-]*image:[[:space:]]*["'\'']\{0,1\}\([^"'\'' ]*\).*/\1/p' | sort -u)

falhas=0
for img in "${imagens[@]}"; do
  if printf '%s\n' "${IGNORAR[@]}" | grep -qxF "$img"; then
    echo "IGNORADA  $img (imagem local)"
    continue
  fi
  if docker manifest inspect "$img" >/dev/null 2>&1; then
    echo "OK        $img"
  else
    echo "NAO EXISTE $img"
    falhas=$((falhas + 1))
  fi
done

if [ "$falhas" -gt 0 ]; then
  echo "::error::$falhas imagem(ns) não encontrada(s) no registry. Confira a tag (erro de digitação?) e se o CI publicou a imagem."
  exit 1
fi
echo "Todas as ${#imagens[@]} imagens conferidas."
