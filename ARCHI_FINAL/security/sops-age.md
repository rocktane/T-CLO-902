# SOPS + age - Secrets chiffres dans Git

## Metaphore

**SOPS** = un **coffre-fort portatif**. Tu mets tes secrets dedans, le cadenas se ferme, et tu peux le laisser dans la rue (= commit dans Git sur GitLab). Seuls ceux qui ont la cle peuvent l'ouvrir.

**age** = le type de cadenas utilise. C'est un systeme de chiffrement moderne, simple, remplace `gpg` (qui est puissant mais complique).

Pourquoi pas Sealed Secrets ? Sealed Secrets chiffre avec une cle cluster-specific : si tu recrees le cluster, tu ne peux plus decrypter tes anciens secrets. SOPS+age est **portable** : la cle est sur ton laptop, independante du cluster.

---

## Role dans l'architecture

Dans le repo gitops, certains fichiers contiennent des valeurs sensibles :
- Mot de passe root MySQL
- Client secret GitLab OAuth
- Tokens divers
- Cles API

Ces fichiers sont stockes **chiffres** (`.sops.yaml` ou `.sops.yml`), committes dans Git. Au deploiement :
- Soit SOPS dechiffre localement (pour `helm install` manuel)
- Soit l'operateur `sops-secrets-operator` dechiffre dans le cluster (pour ArgoCD)

---

## Setup initial (une fois)

```bash
# 1. Generer une cle age
age-keygen -o key.txt
# Public key: age1abc...xyz
# Private key dans key.txt (A STOCKER HORS DE GIT)

# 2. Creer un .sops.yaml a la racine du repo gitops
```

### .sops.yaml (racine du repo gitops)

```yaml
creation_rules:
  - path_regex: \.sops\.ya?ml$
    encrypted_regex: "^(data|stringData)$"     # Chiffre seulement les champs "data" des Secrets
    age: age1abc...xyz                          # La cle publique
```

---

## Exemple : mot de passe MySQL chiffre

### Avant chiffrement (secret-mysql.yaml, ne PAS commiter)

```yaml
apiVersion: v1
kind: Secret
metadata:
  name: mysql-credentials
  namespace: kubequest
type: Opaque
stringData:
  root-password: "monSuperMotDePasse"
  app-password: "passwordDevLaravel"
```

### Chiffrement avec SOPS

```bash
# Renommer avec le suffixe .sops et chiffrer
mv secret-mysql.yaml secret-mysql.sops.yaml
sops --encrypt --in-place secret-mysql.sops.yaml
```

### Apres chiffrement (safe to commit)

```yaml
apiVersion: v1
kind: Secret
metadata:
  name: mysql-credentials
  namespace: kubequest
type: Opaque
stringData:
  root-password: ENC[AES256_GCM,data:xYz...==,iv:...,tag:...,type:str]
  app-password: ENC[AES256_GCM,data:aBc...==,iv:...,tag:...,type:str]
sops:
  age:
    - recipient: age1abc...xyz
      enc: |
        -----BEGIN AGE ENCRYPTED FILE-----
        YWdlLWVuY3J5cHRpb24ub3JnL3YxCi0+IFgyNTUxO...
        -----END AGE ENCRYPTED FILE-----
  encrypted_regex: ^(data|stringData)$
  version: 3.8.0
```

Tu peux commiter ce fichier sur GitLab sans risque. Seul quelqu'un avec la cle age privee peut le dechiffrer.

---

## Dechiffrement dans le cluster : `sops-secrets-operator`

L'operateur lit les fichiers `.sops.yaml` appliques au cluster et les transforme en vrais `Secret` K8s.

### Installation

```yaml
# kubequest-gitops/argocd/applications/sops-secrets-operator.yaml
apiVersion: argoproj.io/v1alpha1
kind: Application
metadata:
  name: sops-secrets-operator
  namespace: argocd
spec:
  source:
    repoURL: https://isindir.github.io/sops-secrets-operator/
    chart: sops-secrets-operator
    targetRevision: 0.16.0
    helm:
      values: |
        secretsAsEnvVars:
          - name: SOPS_AGE_KEY
            valueFrom:
              secretKeyRef:
                name: sops-age-key
                key: keys.txt
  destination:
    server: https://kubernetes.default.svc
    namespace: sops-system
  syncPolicy:
    automated: { prune: true, selfHeal: true }
    syncOptions: [CreateNamespace=true]
```

### Bootstrap : injecter la cle age dans le cluster

C'est le seul secret qu'on ne peut pas stocker chiffre (c'est la cle qui dechiffre les autres).
Deux options :

**Option 1 : via Terraform (recommandee)**
```hcl
# modules/talos/sops-bootstrap.tf
resource "kubernetes_secret" "sops_age" {
  depends_on = [helm_release.argocd]
  metadata {
    name      = "sops-age-key"
    namespace = "sops-system"
  }
  data = {
    "keys.txt" = var.sops_age_private_key     # Injecte depuis une var TF
  }
}
```

Cette var est elle-meme stockee dans un **backend Terraform chiffre** (OCI Object Storage + encryption at rest).

**Option 2 : manuellement une fois**
```bash
kubectl create namespace sops-system
kubectl create secret generic sops-age-key \
  --from-file=keys.txt=$HOME/.config/sops/age/keys.txt \
  -n sops-system
```

---

## Exemple d'utilisation dans le chart app

Structure du repo :

```
apps/kubequest/
├── Chart.yaml
├── values.yaml                         # Valeurs non sensibles
├── values-prod.yaml
├── secrets.sops.yaml                   # Secrets chiffres (commitable)
└── charts/
    └── laravel-app/
        └── templates/
            └── deployment.yaml         # Reference le Secret genere
```

### secrets.sops.yaml

```yaml
# apps/kubequest/secrets.sops.yaml (chiffre)
apiVersion: isindir.github.com/v1alpha3
kind: SopsSecret
metadata:
  name: kubequest-secrets
  namespace: kubequest
spec:
  secretTemplates:
    - name: laravel-env
      stringData:
        APP_KEY: ENC[...]
        DB_PASSWORD: ENC[...]
        MAIL_PASSWORD: ENC[...]
    - name: gitlab-registry
      type: kubernetes.io/dockerconfigjson
      stringData:
        .dockerconfigjson: ENC[...]
```

### Utilisation dans le Deployment

```yaml
# apps/kubequest/charts/laravel-app/templates/deployment.yaml
spec:
  containers:
    - name: laravel
      envFrom:
        - secretRef:
            name: laravel-env           # Genere par sops-secrets-operator
      imagePullSecrets:
        - name: gitlab-registry
```

---

## Workflow developpeur

```bash
# 1. Editer un secret (SOPS ouvre un editeur avec le contenu dechiffre)
sops apps/kubequest/secrets.sops.yaml

# 2. Sauvegarder -> SOPS rechiffre automatiquement
# 3. git diff -> on voit uniquement le changement du champ ENC[...]
# 4. git push -> ArgoCD sync -> sops-operator dechiffre -> Secret applique
```

---

## Securite des cles age

**Ou NE PAS mettre `keys.txt` :**
- Git (jamais !)
- Slack / email
- Terraform state non chiffre

**Ou METTRE `keys.txt` :**
- Password manager (1Password, Bitwarden)
- GitLab CI/CD variables (protected + masked)
- Cluster (dans un Secret apres bootstrap)
- Backup sur une cle USB dans un coffre physique

---

## Comparaison SOPS vs alternatives

| Solution | Avantages | Inconvenients |
|---|---|---|
| **SOPS + age** | Portable, chiffre par champ, lisible en diff | Necessite operateur dans le cluster |
| **Sealed Secrets** | Simple, operateur natif K8s | Lie a un cluster specifique |
| **External Secrets + Vault** | Rotation, audit | Necessite un Vault externe |
| **SOPS + KMS cloud** | Pas de cle a gerer | Vendor lock-in |

Pour ce projet (1 cluster, 1 dev), SOPS+age est le meilleur compromis.

---

## Question de verification

> 1. Si tu perds ton fichier `keys.txt`, peux-tu encore decrypter les secrets committes ?
> 2. Pourquoi on chiffre seulement les champs `data` et `stringData`, pas le fichier entier ?
> 3. Quelle est la difference entre un Secret K8s classique et un `SopsSecret` ?

(Reponses : 1. NON. Impossible. D'ou l'importance des backups en dehors du repo (password manager + cle USB physique). 2. Pour que `git diff` reste lisible (on voit les noms des champs, juste pas les valeurs). Aussi pour ne pas casser le parsing YAML. 3. Un SopsSecret est un CRD qui, une fois applique, est transforme par l'operateur en vrai Secret K8s. Lui-meme est chiffre et commitable.)
