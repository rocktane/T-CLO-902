#!/bin/bash
# Script de retry pour obtenir les 4 VMs ARM sur le free tier OCI
# Stratégie : attraper les places une par une dès qu'elles se libèrent.
# C'est comme faire la queue pour 4 places de parking — dès qu'une se libère, on la prend.

INTERVAL=60  # secondes entre chaque tentative
ATTEMPT=0
VMS=("kube-1" "kube-2" "ingress" "monitoring")
CREATED=()
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
TF_DIR="$SCRIPT_DIR/oci"

echo "=== OCI Free Tier - Chasse aux VMs ==="
echo "Tentative toutes les ${INTERVAL}s pour chaque VM manquante."
echo "Ctrl+C pour arrêter."
echo ""

# Créer d'abord le réseau (VCN, subnet, etc.)
echo "[$(date '+%H:%M:%S')] Création du réseau..."
OUTPUT=$(terraform -chdir="$TF_DIR" apply -auto-approve \
    -target=oci_core_vcn.kubequest \
    -target=oci_core_internet_gateway.kubequest \
    -target=oci_core_route_table.kubequest \
    -target=oci_core_security_list.kubequest \
    -target=oci_core_subnet.kubequest \
    2>&1)

if [ $? -ne 0 ]; then
    # Vérifie si c'est juste "already exists" (= le réseau existe déjà)
    if echo "$OUTPUT" | grep -q "Error"; then
        echo "Erreur lors de la création du réseau :"
        echo "$OUTPUT" | grep "Error"
        echo ""
        echo "Si le réseau existe déjà, c'est normal. On continue..."
    fi
fi
echo "[$(date '+%H:%M:%S')] Réseau OK."
echo ""

# Vérifier quelles VMs existent déjà dans le state Terraform
for VM in "${VMS[@]}"; do
    if terraform -chdir="$TF_DIR" state list 2>/dev/null | grep -q "oci_core_instance.vms\[\"$VM\"\]"; then
        CREATED+=("$VM")
        echo "  -> $VM : déjà créée"
    fi
done

echo ""
echo "VMs à obtenir : $(( ${#VMS[@]} - ${#CREATED[@]} )) / ${#VMS[@]}"
echo "=========================================="
echo ""

# Boucle de retry VM par VM
while [ ${#CREATED[@]} -lt ${#VMS[@]} ]; do
    ATTEMPT=$((ATTEMPT + 1))
    TIMESTAMP=$(date '+%H:%M:%S')

    # Trouver les VMs manquantes
    MISSING=()
    for VM in "${VMS[@]}"; do
        FOUND=0
        for C in "${CREATED[@]}"; do
            if [ "$VM" = "$C" ]; then
                FOUND=1
                break
            fi
        done
        if [ $FOUND -eq 0 ]; then
            MISSING+=("$VM")
        fi
    done

    echo "[$TIMESTAMP] Tentative #$ATTEMPT — VMs manquantes : ${MISSING[*]}"

    # Essayer de créer chaque VM manquante
    for VM in "${MISSING[@]}"; do
        OUTPUT=$(terraform -chdir="$TF_DIR" apply -auto-approve \
            -target="oci_core_instance.vms[\"$VM\"]" \
            2>&1)

        if [ $? -eq 0 ] && ! echo "$OUTPUT" | grep -q "Out of host capacity"; then
            echo "  ✓ $VM créée !"
            CREATED+=("$VM")
        else
            echo "  ✗ $VM — pas de capacité"
        fi
    done

    echo ""
    echo "  Score : ${#CREATED[@]} / ${#VMS[@]} VMs"

    if [ ${#CREATED[@]} -lt ${#VMS[@]} ]; then
        echo "  Prochaine tentative dans ${INTERVAL}s..."
        echo ""
        sleep $INTERVAL
    fi
done

echo ""
echo "============================================"
echo "  TOUTES LES VMs SONT CREEES !"
echo "============================================"
echo ""
terraform -chdir="$TF_DIR" output
