# Scenarios de demo pour la soutenance

## Principe

Replicas = **1 par defaut** + HPA **desactive**. Pourquoi ? Pour **casser des choses en demo** et montrer la difference apres avoir active la resilience.

Chaque scenario est un script dans `kubequest-gitops/scripts/`. Tous utilisent le kubeconfig genere par Terraform.

---

## Ordre de demo recommande (20 minutes)

| # | Duree | Scenario | Ce que ca prouve |
|---|---|---|---|
| 1 | 2 min | **Tour du proprio** : argocd.kubequest.example.com | GitOps en place, tout est Synced/Healthy |
| 2 | 3 min | **Mon app crashe** (replicas=1) | Fragilite sans redondance |
| 3 | 2 min | **On active le scaling** | Resilience instantanee |
| 4 | 3 min | **Load test + HPA** | Auto-scaling sous charge |
| 5 | 3 min | **Zero-downtime deployment** | Bonus 8 en action |
| 6 | 2 min | **Kyverno bloque un deploy non conforme** | Policy-as-code |
| 7 | 2 min | **Hubble montre le trafic en temps reel** | Observabilite eBPF |
| 8 | 3 min | **Velero restore apres desastre** | Disaster recovery |

---

## Scenario 1 : Tour du proprio

Pas de script, juste un navigateur :

```bash
open https://argocd.kubequest.example.com
# Login via GitLab (Dex)
# Montrer : toutes les Applications Synced + Healthy
# Montrer : le graphe de dependance de l'App-of-Apps

open https://grafana.kubequest.example.com
# Dashboard "KubeQuest > App overview"

open https://hubble.kubequest.example.com
# Flux reseau en temps reel
```

---

## Scenario 2 : Mon app crashe (replicas=1)

```bash
# scripts/scenario-2-crash.sh

echo "Etat initial :"
kubectl get pods -n kubequest -l app.kubernetes.io/name=kubequest

echo ""
echo "Je supprime le pod..."
kubectl delete pod -n kubequest -l app.kubernetes.io/name=kubequest

echo ""
echo "Pendant ce temps, je spam des requetes :"
for i in {1..10}; do
  curl -s -o /dev/null -w "%{http_code} " https://app.kubequest.example.com
  sleep 1
done
echo ""

# -> On voit des 502 pendant ~30 sec
# -> Dans Grafana : trou dans les metriques
# -> ArgoCD : status "Progressing" puis "Healthy"
```

Message : "Avec 1 seul replica, si le pod meurt, mes utilisateurs ont des 502 pendant 30 secondes."

---

## Scenario 3 : On active le scaling

```bash
# scripts/scenario-3-scale.sh

echo "On passe a 3 replicas + HPA"
kubectl patch application -n argocd kubequest-app --type=merge -p '
spec:
  source:
    helm:
      parameters:
        - name: laravel-app.replicaCount
          value: "3"
        - name: laravel-app.autoscaling.enabled
          value: "true"
'

kubectl rollout status -n kubequest deployment/kubequest

echo ""
echo "Maintenant on refait la meme casse :"
kubectl delete pod -n kubequest -l app.kubernetes.io/name=kubequest --force --grace-period=0

echo ""
echo "Spam de requetes :"
for i in {1..10}; do
  curl -s -o /dev/null -w "%{http_code} " https://app.kubequest.example.com
  sleep 1
done
# -> 200 200 200 200 200 ... ZERO erreur
```

Message : "Avec 3 replicas, la casse d'un pod est invisible."

---

## Scenario 4 : Load test + HPA

```bash
# scripts/scenario-4-load-test.sh

echo "Lancement d'un load test (1000 requetes, 50 concurrents) :"
hey -n 10000 -c 50 -q 100 https://app.kubequest.example.com/ &

sleep 10

echo ""
echo "Etat des pods :"
kubectl get hpa -n kubequest
# NAME        REFERENCE              TARGETS   MINPODS   MAXPODS   REPLICAS
# kubequest   Deployment/kubequest   85%/80%   1         5         4

# -> HPA scale automatiquement de 3 a 5 pods
# -> Grafana : courbe de CPU qui monte, nombre de pods qui monte
```

Dans Grafana, ouvrir le panel "Kubequest App > CPU vs Replicas" : on voit les deux courbes correler.

---

## Scenario 5 : Zero-downtime deployment

```bash
# scripts/scenario-5-zero-downtime.sh
# Voir app/zero-downtime.md pour les details

APP_URL="https://app.kubequest.example.com/health"

echo "Lancement du load test (60s, 100 req/s) :"
hey -z 60s -c 100 -o csv "$APP_URL" > /tmp/hey.csv &
HEY_PID=$!

sleep 5

echo "En parallele, deploy d'une nouvelle version :"
kubectl set image -n kubequest deployment/kubequest \
  laravel=registry.gitlab.com/yohan/kubequest-app/laravel-app:v1.0.1
kubectl rollout status -n kubequest deployment/kubequest

wait $HEY_PID

TOTAL=$(wc -l < /tmp/hey.csv)
ERRORS=$(awk -F',' '$7 != "200" { count++ } END { print count+0 }' /tmp/hey.csv)
echo "Total: $TOTAL | Errors: $ERRORS"
[ "$ERRORS" -eq 0 ] && echo "ZERO DOWNTIME OK"
```

---

## Scenario 6 : Kyverno bloque un deploy non conforme

```bash
# scripts/scenario-6-kyverno-reject.sh

echo "Je tente de deployer un pod privileged..."

cat <<EOF | kubectl apply -f -
apiVersion: v1
kind: Pod
metadata:
  name: pirate
  namespace: kubequest
spec:
  containers:
    - name: root-shell
      image: alpine:3.19
      command: ["sleep", "3600"]
      securityContext:
        privileged: true
EOF

# Resultat :
# Error from server: admission webhook "validate.kyverno.svc-fail" denied the request:
# policy Pod/kubequest/pirate for resource violation:
# deny-privileged: Les containers privileged sont interdits.
```

Message : "Meme avec les droits admin K8s complets, je ne peux pas deployer un container non conforme. Kyverno fait la police avant que quoi que ce soit n'arrive dans le cluster."

---

## Scenario 7 : Hubble en temps reel

Rien a coder, juste montrer l'UI.

```bash
# 1. Ouvrir Hubble UI
open https://hubble.kubequest.example.com

# 2. Selectionner le namespace kubequest

# 3. En parallele, lancer un load test leger
hey -z 30s -c 10 https://app.kubequest.example.com/ &

# -> Dans Hubble, on voit :
#    cilium-ingress -> kubequest (GET /, 200, 5ms)
#    kubequest -> mysql (SELECT ..., TCP)
#    prometheus -> kubequest (GET /metrics, 200)
```

Pour ajouter du "wow" : tenter une connexion bloquee par policy.

```bash
# 4. Demonstration : connexion bloquee
kubectl run intruder --image=alpine --rm -it \
  --overrides='{"spec":{"containers":[{"name":"i","image":"alpine","command":["sh","-c","wget -T 5 http://kubequest-mysql.kubequest.svc:3306; echo $?"]}]}}'

# -> Dans Hubble : ligne ROUGE "DROPPED by CiliumNetworkPolicy"
```

Message : "J'ai une NetworkPolicy L7. Meme depuis le meme cluster, un pod non autorise ne peut pas joindre MySQL."

---

## Scenario 8 : Velero restore apres desastre

```bash
# scripts/scenario-8-velero-restore.sh

echo "Backup de precaution..."
velero backup create demo-$(date +%s) \
  --include-namespaces kubequest \
  --wait

BACKUP=$(velero backup get -o json | jq -r '.items | sort_by(.status.startTimestamp) | last | .metadata.name')
echo "Backup: $BACKUP"

echo ""
read -p "Pret pour le desastre ? (appuie sur ENTER)"

echo "SUPPRESSION DU NAMESPACE..."
kubectl delete namespace kubequest

echo ""
echo "Etat :"
kubectl get pods -n kubequest 2>&1 || echo "Namespace n'existe plus"

echo ""
read -p "Pret pour le restore ? (appuie sur ENTER)"

velero restore create --from-backup $BACKUP --wait

echo ""
echo "Etat apres restore :"
kubectl get pods -n kubequest
kubectl get pvc -n kubequest

echo ""
echo "Verification : nombre d'utilisateurs dans la DB"
kubectl exec -n kubequest kubequest-mysql-0 -- \
  mysql -u root -p"$MYSQL_ROOT_PASSWORD" -e "SELECT COUNT(*) FROM kubequest.users"
```

Message : "Un desastre complet (namespace supprime, app en panne, DB perdue) est reparable en moins de 5 minutes. Sans ouvrir la console OCI."

---

## Scenarios bonus (si on a le temps)

### 9. Upgrade Talos sans downtime

```bash
# scripts/scenario-9-talos-upgrade.sh

echo "Upgrade du noeud ingress vers Talos 1.9"
talosctl upgrade --nodes <ingress-ip> \
  --image ghcr.io/siderolabs/installer:v1.9.0

# -> Le noeud drain, reboot, rejoint le cluster
# -> Pendant ce temps, le trafic continue sur les autres noeuds
```

### 10. Rollback via git

```bash
# scripts/scenario-10-rollback.sh

echo "Deploy d'une version volontairement bugee (memory leak)"
# Le pipeline CI build, scan Trivy passe (pas de CVE, juste du code foireux)
# La nouvelle image arrive via ArgoCD sync
# -> Les pods commencent a etre OOMKilled

kubectl get pods -n kubequest -w
# kubequest-xxx    0/1  CrashLoopBackOff

echo "Fix : git revert dans kubequest-gitops"
cd kubequest-gitops
git revert HEAD
git push

# -> ArgoCD sync automatiquement
# -> Tout revient au vert
```

---

## Prerequis avant la demo

```bash
# Verifier que tout est green
kubectl get applications -n argocd
# Toutes "Synced" + "Healthy"

# Verifier les URLs
for url in \
  argocd.kubequest.example.com \
  grafana.kubequest.example.com \
  hubble.kubequest.example.com \
  headlamp.kubequest.example.com \
  app.kubequest.example.com; do
  echo -n "$url: "
  curl -s -o /dev/null -w "%{http_code}\n" https://$url
done

# S'assurer qu'un backup Velero existe
velero backup create pre-soutenance --wait
```

---

## Conseils de presentation

1. **Commence par le resultat**, pas l'archi. Ouvre ArgoCD et dis "voici ce qui tourne, 15+ composants, 3 clics dans Git et tout est synced".
2. **Raconte l'histoire** : "je suis seul, j'ai besoin d'une infra pro, voila comment j'ai fait".
3. **Montre la casse AVANT la resilience**. Le jury retient le "avant/apres".
4. **Hubble** est le moment WOW. Garde-le pour la fin.
5. **Velero restore** est le moment WOW 2. Fais-le en direct sans filet.

---

## Question de verification

> 1. Si pendant la demo le scenario 8 (Velero) echoue, qu'est-ce que tu fais ?
> 2. Pourquoi c'est important de tester TOUS les scenarios avant la soutenance ?
> 3. Si le jury demande "et qu'est-ce qui se passe si on perd la region OCI entiere ?" - que reponds-tu ?

(Reponses : 1. Plan B : montrer le backup qui existe dans OCI Object Storage UI, expliquer la procedure theorique. Mieux : avoir un deuxieme cluster de spare. 2. Parce que "ca marche chez moi" = ca casse au moment T. Faire un dry-run complet 24h avant. 3. Les backups Velero sont dans Object Storage avec versioning. En multi-region, on pourrait repliquer vers une autre region. Pour ce projet free tier, on accepte le risque region-wide.)
