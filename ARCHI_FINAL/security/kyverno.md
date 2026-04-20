# Kyverno - Policy Engine

## Metaphore

**Kyverno** = le **videur** a l'entree du cluster. Chaque fois qu'un pod veut etre cree, Kyverno regarde le manifest et verifie les regles :
- "Tu tournes en root ? REFUSE."
- "Tu n'as pas de `limits` ? REFUSE."
- "Tu n'as pas de label `app.kubernetes.io/name` ? REFUSE."
- "Ton image vient d'un registry inconnu ? REFUSE."

Difference avec **OPA/Gatekeeper** : OPA utilise le langage **Rego** (complique, a apprendre). Kyverno utilise **du YAML**, comme les autres manifests K8s. Donc : courbe d'apprentissage zero si tu connais deja K8s.

---

## Role dans l'architecture

Kyverno est un **admission controller** qui s'interface avec l'API K8s. Chaque `kubectl apply` passe par lui avant d'etre enregistre dans etcd.

3 modes :
- **enforce** : bloque les ressources non conformes
- **audit** : laisse passer mais log une violation (pour commencer doucement)
- **mutate** : modifie automatiquement la ressource (ex: ajoute un label manquant)

---

## Installation via ArgoCD

```yaml
# kubequest-gitops/argocd/applications/kyverno.yaml
apiVersion: argoproj.io/v1alpha1
kind: Application
metadata:
  name: kyverno
  namespace: argocd
spec:
  project: platform
  source:
    repoURL: https://kyverno.github.io/kyverno/
    chart: kyverno
    targetRevision: 3.2.6
    helm:
      values: |
        admissionController:
          replicas: 1
          nodeSelector:
            node-role.kubernetes.io/control-plane: ""
        backgroundController:
          enabled: true
        reportsController:
          enabled: true
  destination:
    server: https://kubernetes.default.svc
    namespace: kyverno
  syncPolicy:
    automated: { prune: true, selfHeal: true }
    syncOptions: [CreateNamespace=true]
```

Une seconde Application pour les policies elles-memes :

```yaml
# kubequest-gitops/argocd/applications/kyverno-policies.yaml
apiVersion: argoproj.io/v1alpha1
kind: Application
metadata:
  name: kyverno-policies
  namespace: argocd
spec:
  source:
    repoURL: https://gitlab.com/yohan/kubequest-gitops.git
    path: platform/kyverno/policies
    targetRevision: main
  destination:
    server: https://kubernetes.default.svc
    namespace: kyverno
```

---

## Les policies (1 fichier par regle)

### require-labels.yaml

```yaml
apiVersion: kyverno.io/v1
kind: ClusterPolicy
metadata:
  name: require-labels
  annotations:
    policies.kyverno.io/severity: medium
    policies.kyverno.io/description: |
      Tous les Deployment doivent avoir les labels recommandes par Kubernetes.
spec:
  validationFailureAction: Enforce
  rules:
    - name: require-app-labels
      match:
        any:
          - resources:
              kinds: ["Deployment", "StatefulSet", "DaemonSet"]
      validate:
        message: "Le label 'app.kubernetes.io/name' est obligatoire."
        pattern:
          metadata:
            labels:
              app.kubernetes.io/name: "?*"
              app.kubernetes.io/managed-by: "?*"
```

### require-limits.yaml

```yaml
apiVersion: kyverno.io/v1
kind: ClusterPolicy
metadata:
  name: require-resource-limits
spec:
  validationFailureAction: Enforce
  rules:
    - name: require-limits
      match:
        any:
          - resources:
              kinds: ["Pod"]
      validate:
        message: "Les containers doivent declarer des requests et limits."
        pattern:
          spec:
            containers:
              - resources:
                  limits:
                    cpu: "?*"
                    memory: "?*"
                  requests:
                    cpu: "?*"
                    memory: "?*"
```

### deny-privileged.yaml

```yaml
apiVersion: kyverno.io/v1
kind: ClusterPolicy
metadata:
  name: deny-privileged
spec:
  validationFailureAction: Enforce
  rules:
    - name: deny-privileged
      match:
        any:
          - resources:
              kinds: ["Pod"]
      validate:
        message: "Les containers privileged sont interdits."
        pattern:
          spec:
            containers:
              - =(securityContext):
                  =(privileged): "false"
            =(initContainers):
              - =(securityContext):
                  =(privileged): "false"
```

### require-probes.yaml

```yaml
apiVersion: kyverno.io/v1
kind: ClusterPolicy
metadata:
  name: require-probes
spec:
  validationFailureAction: Enforce
  rules:
    - name: require-readiness-probe
      match:
        any:
          - resources:
              kinds: ["Deployment", "StatefulSet"]
      validate:
        message: "Les containers doivent avoir une readinessProbe."
        pattern:
          spec:
            template:
              spec:
                containers:
                  - readinessProbe:
                      "=(httpGet|tcpSocket|exec)": "?*"
```

### require-non-root.yaml

```yaml
apiVersion: kyverno.io/v1
kind: ClusterPolicy
metadata:
  name: require-non-root
spec:
  validationFailureAction: Enforce
  rules:
    - name: run-as-non-root
      match:
        any:
          - resources:
              kinds: ["Pod"]
              namespaces: ["kubequest"]
      validate:
        message: "Les pods doivent tourner en non-root (runAsNonRoot: true)."
        pattern:
          spec:
            =(securityContext):
              =(runAsNonRoot): "true"
            containers:
              - =(securityContext):
                  =(runAsNonRoot): "true"
```

### restrict-image-registries.yaml

```yaml
apiVersion: kyverno.io/v1
kind: ClusterPolicy
metadata:
  name: restrict-image-registries
spec:
  validationFailureAction: Enforce
  rules:
    - name: validate-registries
      match:
        any:
          - resources:
              kinds: ["Pod"]
              namespaces: ["kubequest"]
      validate:
        message: "Images autorisees : registry.gitlab.com, bitnami, registry.k8s.io"
        pattern:
          spec:
            containers:
              - image: "registry.gitlab.com/* | docker.io/bitnami/* | registry.k8s.io/*"
```

---

## Validation en CI (pre-merge)

On peut executer Kyverno **sur les manifests rendered par Helm**, avant meme de merger. Dans le pipeline du repo gitops :

```yaml
# kubequest-gitops/.gitlab-ci.yml
stages: [lint, scan]

helm-lint:
  stage: lint
  image: alpine/helm:latest
  script:
    - helm lint apps/kubequest/
    - helm lint apps/kubequest/charts/laravel-app/

kyverno-validate:
  stage: scan
  image: ghcr.io/kyverno/kyverno-cli:latest
  script:
    - helm template apps/kubequest/ > /tmp/rendered.yaml
    - kyverno apply platform/kyverno/policies/ --resource /tmp/rendered.yaml
```

Si un manifest viole une policy, le pipeline echoue **avant** le merge. Les non-conformites ne touchent jamais le cluster.

---

## Demo parlante

```bash
# Tenter de deployer un pod privileged
cat <<EOF | kubectl apply -f -
apiVersion: v1
kind: Pod
metadata:
  name: pirate
  namespace: kubequest
spec:
  containers:
    - name: root-shell
      image: alpine
      securityContext:
        privileged: true
EOF

# Resultat :
# Error from server: admission webhook "validate.kyverno.svc-fail" denied the request:
# policy Pod/kubequest/pirate for resource violation:
# deny-privileged: Les containers privileged sont interdits.
```

Message au jury : "Meme avec les droits admin K8s, je ne peux pas deployer un pod non conforme. Kyverno est independant du RBAC."

---

## Question de verification

> 1. Quelle est la difference entre `validationFailureAction: Enforce` et `Audit` ?
> 2. Si Kyverno est dans un etat casse, est-ce que les `kubectl apply` continuent de marcher ?
> 3. Ou recuperer les rapports de violations existantes ?

(Reponses : 1. Enforce bloque, Audit log seulement. Commencer toujours en Audit pour detecter les violations existantes sans tout casser. 2. Selon le `failurePolicy` du webhook : `Fail` = tout bloque si Kyverno down (risque), `Ignore` = tout passe (moins sur). Kyverno defaut = Fail. 3. `kubectl get policyreport -A` ou `kubectl get clusterpolicyreport`.)
