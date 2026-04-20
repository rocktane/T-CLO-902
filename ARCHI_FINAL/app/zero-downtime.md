# Zero-downtime deployment (Bonus 8)

## Metaphore

**Zero-downtime** = **changer les roues d'une voiture sans s'arreter**. Techniquement : une voiture normale ne peut pas. Mais si tu as 4 roues et une roue de secours, tu peux retirer une roue, en mettre une neuve, passer a la suivante.

En K8s : tu as plusieurs pods, tu remplaces ceux-ci **un par un**, en gardant toujours assez de pods operationnels pour absorber le trafic.

Resultat : zero requete HTTP 5xx pendant un deploiement.

---

## Role dans l'architecture

Zero-downtime est une **exigence du bonus 8**. On l'implemente via 5 mecanismes cumules :

1. **RollingUpdate** avec `maxUnavailable: 0`
2. **readinessProbe** (ne route que vers les pods prets)
3. **livenessProbe** (redemarre les pods bloques)
4. **preStop hook + terminationGracePeriod** (fermeture propre)
5. **PodDisruptionBudget** (empeche K8s de trop drainer en une fois)

---

## 1. Strategy RollingUpdate (dans deployment.yaml)

```yaml
spec:
  strategy:
    type: RollingUpdate
    rollingUpdate:
      maxUnavailable: 0                    # JAMAIS moins de pods que le minimum
      maxSurge: 1                          # Cree 1 nouveau pod AVANT de supprimer l'ancien
```

**Effet** : avec `replicas: 3`, lors d'un update :
- K8s cree un 4e pod avec la nouvelle image
- Attend qu'il soit `Ready` (readinessProbe OK)
- Supprime 1 ancien pod
- Repete pour chaque ancien pod

Tu as donc toujours entre 3 et 4 pods operationnels. Jamais moins de 3.

> **Attention avec replicas=1** : si `maxUnavailable: 0` et `replicas: 1`, K8s doit d'abord creer le nouveau (surge), donc tu as 2 pods temporairement. Pour de la vraie resilience en demo, passer a `replicas: 2` minimum.

---

## 2. readinessProbe

```yaml
spec:
  template:
    spec:
      containers:
        - name: laravel
          readinessProbe:
            httpGet:
              path: /health
              port: 80
            initialDelaySeconds: 5         # Attend 5s avant le premier check
            periodSeconds: 5               # Check toutes les 5s
            timeoutSeconds: 3
            failureThreshold: 3            # 3 echecs = pod retire du Service
            successThreshold: 1
```

**Effet** : le Service ne route des requetes QUE vers les pods dont la probe `/health` repond 200.

Un nouveau pod qui demarre (migration DB, cache warmup, etc.) ne recoit aucun trafic tant qu'il n'est pas pret.

Endpoint Laravel `/health` (a implementer dans l'app) :

```php
// routes/web.php
Route::get('/health', function () {
    try {
        DB::connection()->getPdo();
        return response()->json(['status' => 'healthy'], 200);
    } catch (\Exception $e) {
        return response()->json(['status' => 'unhealthy'], 503);
    }
});
```

---

## 3. livenessProbe

```yaml
livenessProbe:
  httpGet:
    path: /health
    port: 80
  initialDelaySeconds: 15                  # Laisse plus de temps que readiness
  periodSeconds: 10
  failureThreshold: 3
```

**Effet** : si le pod ne repond plus (deadlock, boucle infinie), K8s le kill et en cree un nouveau.

Important : `initialDelaySeconds` doit etre **plus long** que le demarrage reel de l'app, sinon K8s tue le pod avant qu'il ait eu le temps de demarrer.

---

## 4. preStop hook + terminationGracePeriod

```yaml
spec:
  template:
    spec:
      terminationGracePeriodSeconds: 30

      containers:
        - name: laravel
          lifecycle:
            preStop:
              exec:
                command: ["/bin/sh", "-c", "sleep 10"]
                # Attend 10s pour que l'Ingress retire le pod du pool
                # AVANT que le process soit stoppe
```

**Pourquoi c'est crucial** : quand K8s supprime un pod :
1. Il envoie `SIGTERM`
2. Il envoie un signal a l'Ingress pour retirer le pod
3. Mais l'Ingress met quelques secondes a reagir
4. Pendant ce temps, le pod peut encore recevoir des requetes MAIS le process est en train de mourir -> HTTP 502

Le `preStop: sleep 10` fait que le pod attend 10s AVANT que `SIGTERM` soit envoye. Pendant ces 10s, l'Ingress a le temps de retirer le pod du pool. Pas une seule requete perdue.

---

## 5. PodDisruptionBudget (pdb.yaml)

```yaml
# apps/kubequest/charts/laravel-app/templates/pdb.yaml
apiVersion: policy/v1
kind: PodDisruptionBudget
metadata:
  name: {{ .Release.Name }}
spec:
  minAvailable: 1                          # Au moins 1 pod toujours dispo
  selector:
    matchLabels:
      {{- include "laravel-app.selectorLabels" . | nindent 6 }}
```

**Effet** : si K8s veut drainer un noeud (upgrade Talos, maintenance), il ne peut pas violer le PDB.

Avec `replicas: 3` et `minAvailable: 1`, K8s peut drainer 2 pods en meme temps max. Avec `minAvailable: 2`, seulement 1.

Pour une demande forte : utiliser `maxUnavailable: 50%` (plus flexible).

---

## Le deployment.yaml complet (recap)

```yaml
apiVersion: apps/v1
kind: Deployment
metadata:
  name: {{ .Release.Name }}
spec:
  replicas: {{ .Values.replicaCount }}
  strategy:
    type: RollingUpdate
    rollingUpdate:
      maxUnavailable: 0
      maxSurge: 1
  selector:
    matchLabels: {{- include "laravel-app.selectorLabels" . | nindent 6 }}
  template:
    metadata:
      labels: {{- include "laravel-app.labels" . | nindent 8 }}
    spec:
      terminationGracePeriodSeconds: 30
      containers:
        - name: laravel
          image: "{{ .Values.image.registry }}/{{ .Values.image.repository }}:{{ .Values.image.tag }}"
          ports:
            - containerPort: 80
          readinessProbe:
            httpGet: { path: /health, port: 80 }
            initialDelaySeconds: 5
            periodSeconds: 5
          livenessProbe:
            httpGet: { path: /health, port: 80 }
            initialDelaySeconds: 15
            periodSeconds: 10
          lifecycle:
            preStop:
              exec:
                command: ["/bin/sh", "-c", "sleep 10"]
          resources:
            requests: { cpu: 100m, memory: 128Mi }
            limits:   { cpu: 500m, memory: 512Mi }
```

---

## Demo en soutenance

Le script `scripts/demo-zero-downtime.sh` du repo gitops :

```bash
#!/bin/bash
# demo-zero-downtime.sh
# Lance des requetes en continu pendant un helm upgrade et verifie 0 erreurs HTTP

set -e

APP_URL="https://app.kubequest.example.com/health"
DURATION=60

echo "1. On scale a 3 replicas pour voir le rolling update"
kubectl scale -n kubequest deployment/kubequest --replicas=3
sleep 20

echo "2. Lancement du load test (100 req/sec pendant ${DURATION}s)"
hey -z ${DURATION}s -c 100 -o csv "$APP_URL" > /tmp/requests.csv &
HEY_PID=$!

sleep 5

echo "3. En parallele, on deploye une nouvelle image"
kubectl set image -n kubequest deployment/kubequest \
  laravel=registry.gitlab.com/yohan/kubequest-app/laravel-app:v1.0.1
kubectl rollout status -n kubequest deployment/kubequest

wait $HEY_PID

echo "4. Resultat :"
TOTAL=$(wc -l < /tmp/requests.csv)
ERRORS=$(awk -F',' '$7 != "200" { count++ } END { print count+0 }' /tmp/requests.csv)
echo "   Total requests: $TOTAL"
echo "   Non-200:        $ERRORS"
[ "$ERRORS" -eq 0 ] && echo "ZERO DOWNTIME OK" || echo "FAIL: $ERRORS errors"
```

Lancement :

```bash
./scripts/demo-zero-downtime.sh
# Total requests: 6234
# Non-200:        0
# ZERO DOWNTIME OK
```

Message au jury : "Pendant qu'une nouvelle version est deployee, aucun utilisateur n'a eu d'erreur."

---

## Cas particulier : migrations DB

Si ta nouvelle version fait un `ALTER TABLE`, tu dois faire des migrations **backward-compatibles** :

- Version N : lit ancien schema
- Migration applique le nouveau schema (rajoute une colonne, ne supprime rien)
- Version N+1 : lit nouveau schema
- Quelques jours plus tard, version N+2 : supprime l'ancienne colonne

Sinon : pendant le rolling update, la version N tourne avec le nouveau schema -> erreurs.

---

## Question de verification

> 1. Pourquoi `maxUnavailable: 0` est crucial ?
> 2. Si un pod plante pendant un rolling update (n'atteint jamais "Ready"), que se passe-t-il ?
> 3. Pourquoi `preStop: sleep 10` n'est pas aussi sale qu'il en a l'air ?

(Reponses : 1. Il garantit qu'a aucun moment on a moins de pods que le minimum. Avec `maxUnavailable: 1` et `replicas: 2`, K8s pourrait supprimer un pod AVANT que le nouveau soit pret -> 1 seul pod actif temporairement. 2. K8s bloque le rolling update, les anciens pods continuent de tourner. `kubectl rollout status` montre une erreur. On rollback avec `kubectl rollout undo`. 3. Il ne bloque pas vraiment : `SIGTERM` sera envoye apres 10s OU quand `terminationGracePeriodSeconds` expire. C'est un compromis pour laisser le Service retirer le pod du pool avant qu'il meurt.)
