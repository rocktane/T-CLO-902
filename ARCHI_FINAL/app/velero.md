# Velero - Backup & Restore du cluster

## Metaphore

**Velero** = une **photocopieuse geante**. Il prend une "photo" complete du cluster K8s (tous les manifests + les donnees des PVs) et la range dans un coffre externe (OCI Object Storage).

En cas de desastre :
- Un namespace supprime par erreur ? `velero restore` -> tout revient
- Le cluster entier perdu ? Recree un cluster vide, `velero restore` -> tout revient
- Migration vers un autre cloud ? Backup ici, restore la-bas -> tout fonctionne

Difference avec un `mysqldump` : mysqldump = une table a la fois. Velero = **tout** en une fois (deployments, services, secrets, PVs, ConfigMaps, Custom Resources).

---

## Role dans l'architecture

Deploye par ArgoCD. Stocke les backups dans un bucket OCI Object Storage. Schedule quotidien par defaut, on-demand pour les moments critiques.

Non obligatoire pour le sujet mais ajoute un **"wow factor"** pour la soutenance (demo restore = impressionnant).

---

## Stockage sur OCI Object Storage (compatible S3)

Velero parle S3. OCI Object Storage a une **API S3 compatible**. Il faut :

1. Creer un bucket OCI (via Terraform)
2. Creer une "customer secret key" (equivalent access_key/secret_key S3)
3. Le Velero S3 config utilise l'endpoint OCI S3

### Dans le repo terraform

```hcl
# modules/network/oci-storage.tf (nouveau)
resource "oci_objectstorage_bucket" "velero" {
  compartment_id = var.compartment_id
  namespace      = data.oci_objectstorage_namespace.ns.namespace
  name           = "kubequest-velero-backups"
  access_type    = "NoPublicAccess"
  versioning     = "Enabled"
}

output "velero_bucket_name" {
  value = oci_objectstorage_bucket.velero.name
}

output "velero_s3_endpoint" {
  value = "https://${data.oci_objectstorage_namespace.ns.namespace}.compat.objectstorage.${var.region}.oraclecloud.com"
}
```

Puis dans OCI Console : User Settings -> Customer Secret Keys -> Generate. On recupere `access_key` et `secret_key`.

---

## Installation via ArgoCD

```yaml
# kubequest-gitops/argocd/applications/velero.yaml
apiVersion: argoproj.io/v1alpha1
kind: Application
metadata:
  name: velero
  namespace: argocd
spec:
  project: platform
  source:
    repoURL: https://vmware-tanzu.github.io/helm-charts
    chart: velero
    targetRevision: 7.2.1
    helm:
      valueFiles:
        - $values/platform/velero/values.yaml
  sources:
    - repoURL: https://gitlab.com/yohan/kubequest-gitops.git
      targetRevision: main
      ref: values
  destination:
    server: https://kubernetes.default.svc
    namespace: velero
  syncPolicy:
    automated: { prune: true, selfHeal: true }
    syncOptions: [CreateNamespace=true]
```

---

## values.yaml

```yaml
# kubequest-gitops/platform/velero/values.yaml

# Provider S3 (compatible OCI)
configuration:
  backupStorageLocation:
    - name: default
      provider: aws
      bucket: kubequest-velero-backups
      config:
        region: eu-marseille-1
        s3ForcePathStyle: "true"
        s3Url: https://<tenancy>.compat.objectstorage.eu-marseille-1.oraclecloud.com

  volumeSnapshotLocation:
    - name: default
      provider: aws
      config:
        region: eu-marseille-1

# Credentials (depuis Secret SOPS)
credentials:
  useSecret: true
  existingSecret: velero-s3-credentials

# Plugins
initContainers:
  - name: velero-plugin-for-aws
    image: velero/velero-plugin-for-aws:v1.10.0
    volumeMounts:
      - mountPath: /target
        name: plugins

# Node selector sur monitoring (repartit la charge)
nodeSelector:
  node-role: monitoring
tolerations:
  - key: dedicated
    value: monitoring
    effect: NoSchedule

# Backup de donnees via Restic (pour les PVs)
deployNodeAgent: true
nodeAgent:
  tolerations:
    - operator: Exists

# Metrics pour Prometheus
metrics:
  enabled: true
  serviceMonitor:
    enabled: true
    additionalLabels:
      release: kube-prometheus-stack
```

---

## Secret velero-s3-credentials (chiffre SOPS)

```yaml
# apps/kubequest/secrets.sops.yaml (section)
- name: velero-s3-credentials
  namespace: velero
  stringData:
    cloud: |
      [default]
      aws_access_key_id=<oci_customer_key_id>
      aws_secret_access_key=<oci_customer_secret>
```

---

## Schedule de backup quotidien

```yaml
# kubequest-gitops/platform/velero/schedules/daily-backup.yaml
apiVersion: velero.io/v1
kind: Schedule
metadata:
  name: daily-full
  namespace: velero
spec:
  schedule: "0 2 * * *"                  # Tous les jours a 2h du matin
  template:
    includedNamespaces:
      - kubequest
      - monitoring
    storageLocation: default
    ttl: 168h0m0s                        # Backups gardes 7 jours
    includeClusterResources: true
    defaultVolumesToFsBackup: true       # Backup les PVs via restic
```

Applique automatiquement par ArgoCD.

---

## Commandes courantes

```bash
# Lister les backups
velero backup get

# Backup manuel a la demande (avant une grosse operation)
velero backup create pre-demo-$(date +%s) \
  --include-namespaces kubequest \
  --wait

# Lister les restores
velero restore get

# Restore d'un backup
velero restore create --from-backup pre-demo-1712... \
  --wait

# Logs
velero backup logs pre-demo-1712...
```

---

## Demo en soutenance

```bash
# --- Scenario desastre : un dev supprime le namespace par erreur ---

# 1. Faire un backup avant
velero backup create pre-demo --include-namespaces kubequest --wait

# 2. Desastre !
kubectl delete namespace kubequest
# -> App down, MySQL supprime, PV supprime, TOUT perdu

# 3. Montrer au jury que tout est detruit
kubectl get pods -n kubequest
# Error: No resources found

# 4. Restore complet
velero restore create --from-backup pre-demo --wait

# 5. Tout revient
kubectl get pods -n kubequest
# NAME                          STATUS
# kubequest-xxx                 Running
# kubequest-mysql-0             Running

# 6. Verifier que les donnees MySQL sont revenues
kubectl exec -n kubequest kubequest-mysql-0 -- \
  mysql -u root -p... -e "SELECT COUNT(*) FROM kubequest.users"
```

Message : "Un desastre complet est reparable en moins de 5 minutes, 0 clic dans la console OCI."

---

## Backup vs Restic vs CSI snapshots

Velero a 3 methodes pour backup les PVs :

| Methode | Comment | Avantages | Inconvenients |
|---|---|---|---|
| **Restic / Kopia** | Copie les fichiers du PV | Portable, marche partout | Lent pour gros PVs |
| **CSI snapshots** | Snapshot natif du storage cloud | Tres rapide | Necessite CSI driver avec snapshots (OCI OK) |
| **Native provider** | Snapshot via API cloud | Rapide, integre | Specifique au cloud |

Pour ce projet, **Restic (fs-backup)** est le plus simple : marche partout, pas de config supplementaire.

---

## Monitoring Velero

Dashboards Grafana inclus : "Velero Overview" (succes / echecs des backups, duree, taille).

Alerte recommandee :

```yaml
- alert: VeleroBackupFailed
  expr: velero_backup_failure_total > 0
  for: 15m
  labels: { severity: critical }
  annotations:
    summary: "Velero backup failed in last 15 minutes"
```

---

## Question de verification

> 1. Pourquoi stocker les backups sur Object Storage et pas dans un PV K8s ?
> 2. Que se passe-t-il si tu supprimes tout l'etat Terraform mais que les backups Velero sont dans OCI Object Storage ?
> 3. Quelle est la difference entre un `Schedule` et un `Backup` Velero ?

(Reponses : 1. Si le cluster meurt, un backup stocke **dans** le cluster est perdu. Object Storage est externe, survit au cluster, voire a toute la region si on replique. 2. Les backups survivent. Tu recrees l'infra avec Terraform, re-installes Velero avec le meme bucket, et `velero restore` revient. C'est le point de "disaster recovery" complet. 3. `Schedule` = definition d'un cron qui genere des `Backup` a intervalle regulier. `Backup` = l'acte individuel de faire un backup a un instant T.)
