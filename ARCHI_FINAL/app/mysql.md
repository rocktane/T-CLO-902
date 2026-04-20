# MySQL - Base de donnees via bitnami/mysql

## Metaphore

**MySQL en Kubernetes** = une **entrepot de documents**. Le probleme : les pods K8s sont **ephemeres** (si un pod meurt, il renait ailleurs SANS ses donnees). Donc il faut un **disque externe** (PersistentVolume) qui survit au pod.

**bitnami/mysql** = un kit IKEA pre-concu qui te donne :
- Un `StatefulSet` (pour l'ordre + l'identite stable du pod)
- Un `PersistentVolumeClaim` (le disque externe)
- Un `Service` headless (DNS stable : `kubequest-mysql-0.kubequest-mysql`)
- Des `Secret` pour les mots de passe
- Un ServiceMonitor pour Prometheus

---

## Role dans l'architecture

Utilise comme **dependency** du chart umbrella `kubequest`. Pas d'installation separee, c'est le chart `laravel-app` qui le pull.

```yaml
# apps/kubequest/Chart.yaml
dependencies:
  - name: mysql
    version: 11.1.x
    repository: https://charts.bitnami.com/bitnami
    condition: mysql.enabled
```

```bash
# A faire une fois (et a chaque update de version)
cd apps/kubequest
helm dependency update
# Telecharge mysql-11.1.x.tgz dans charts/
git add charts/mysql-*.tgz
```

---

## values.yaml (override du chart officiel)

```yaml
# apps/kubequest/values.yaml (section mysql)
mysql:
  enabled: true

  architecture: standalone                  # Pas de replication (OCI free tier)

  auth:
    # Mots de passe via SOPS (voir security/sops-age.md)
    existingSecret: mysql-credentials
    # Le Secret doit contenir : mysql-root-password, mysql-password, mysql-replication-password
    database: kubequest
    username: laravel

  primary:
    # Placement
    nodeSelector:
      node-role: app
    tolerations: []

    # Stockage persistant (OCI Block Volume via CSI)
    persistence:
      enabled: true
      storageClass: oci-bv                 # StorageClass OCI (installee par defaut)
      size: 8Gi
      accessModes: ["ReadWriteOnce"]

    resources:
      requests: { cpu: 100m, memory: 256Mi }
      limits:   { cpu: 500m, memory: 512Mi }

    # Probes
    livenessProbe:
      enabled: true
      initialDelaySeconds: 120
    readinessProbe:
      enabled: true
      initialDelaySeconds: 30

    # Configuration MySQL
    configuration: |-
      [mysqld]
      default_authentication_plugin=mysql_native_password
      skip-name-resolve
      explicit_defaults_for_timestamp
      basedir=/opt/bitnami/mysql
      plugin_dir=/opt/bitnami/mysql/lib/plugin
      port=3306
      socket=/opt/bitnami/mysql/tmp/mysql.sock
      datadir=/bitnami/mysql/data
      tmpdir=/opt/bitnami/mysql/tmp
      max_allowed_packet=16M
      bind-address=0.0.0.0
      pid-file=/opt/bitnami/mysql/tmp/mysqld.pid
      log-error=/opt/bitnami/mysql/logs/mysqld.log
      character-set-server=UTF8
      collation-server=utf8_general_ci
      slow_query_log=1
      slow_query_log_file=/opt/bitnami/mysql/logs/mysqld-slow.log
      long_query_time=2

  # Metrics exporter pour Prometheus
  metrics:
    enabled: true
    serviceMonitor:
      enabled: true
      labels:
        release: kube-prometheus-stack
```

---

## Secret MySQL chiffre SOPS

```yaml
# apps/kubequest/secrets.sops.yaml (extrait dechiffre)
apiVersion: isindir.github.com/v1alpha3
kind: SopsSecret
metadata:
  name: kubequest-secrets
  namespace: kubequest
spec:
  secretTemplates:
    - name: mysql-credentials
      stringData:
        mysql-root-password: "strong-root-pass"
        mysql-password: "strong-laravel-pass"
        mysql-replication-password: "strong-repl-pass"
```

Voir [../security/sops-age.md](../security/sops-age.md) pour le workflow de chiffrement.

---

## Connexion de l'app Laravel a MySQL

Dans le ConfigMap de l'app :

```yaml
# apps/kubequest/charts/laravel-app/templates/configmap.yaml
data:
  DB_HOST: "kubequest-mysql"              # Service ClusterIP du chart bitnami
  DB_PORT: "3306"
  DB_DATABASE: "kubequest"
  DB_USERNAME: "laravel"
```

Le mot de passe vient du Secret :

```yaml
# Dans le deployment.yaml
envFrom:
  - secretRef:
      name: laravel-env                   # Contient DB_PASSWORD, APP_KEY, etc.
```

Et l'`laravel-env` est genere depuis `secrets.sops.yaml`.

---

## NetworkPolicy : MySQL isole

```yaml
# apps/kubequest/charts/laravel-app/templates/networkpolicy.yaml (extrait)
apiVersion: cilium.io/v2
kind: CiliumNetworkPolicy
metadata:
  name: mysql
  namespace: kubequest
spec:
  endpointSelector:
    matchLabels:
      app.kubernetes.io/name: mysql
  ingress:
    # Seule l'app Laravel peut parler a MySQL
    - fromEndpoints:
        - matchLabels:
            app.kubernetes.io/name: kubequest
      toPorts:
        - ports:
            - port: "3306"
              protocol: TCP
    # Prometheus exporter pour les metriques
    - fromEndpoints:
        - matchLabels:
            app.kubernetes.io/name: prometheus
      toPorts:
        - ports:
            - port: "9104"
              protocol: TCP
  egress:
    # DNS uniquement
    - toEndpoints:
        - matchLabels:
            "k8s:io.kubernetes.pod.namespace": kube-system
            "k8s:k8s-app": kube-dns
      toPorts:
        - ports:
            - port: "53"
              protocol: UDP
```

Personne d'autre que Laravel (et Prometheus pour les metrics) ne peut se connecter a MySQL.

---

## Migrations Laravel

Options pour faire tourner `php artisan migrate` :

### Option 1 : initContainer (simple)

```yaml
# Dans deployment.yaml de laravel-app
spec:
  template:
    spec:
      initContainers:
        - name: migrate
          image: "{{ .Values.image.registry }}/{{ .Values.image.repository }}:{{ .Values.image.tag }}"
          command: ["php", "artisan", "migrate", "--force"]
          envFrom:
            - configMapRef:
                name: {{ .Release.Name }}-config
            - secretRef:
                name: {{ .Values.secrets.envFrom }}
```

Probleme : tourne a chaque redeploy, meme si pas de nouvelle migration.

### Option 2 : Helm hook pre-upgrade (plus propre)

```yaml
# apps/kubequest/charts/laravel-app/templates/migration-job.yaml
apiVersion: batch/v1
kind: Job
metadata:
  name: {{ .Release.Name }}-migrate-{{ .Release.Revision }}
  annotations:
    "helm.sh/hook": pre-upgrade,pre-install
    "helm.sh/hook-delete-policy": before-hook-creation,hook-succeeded
spec:
  template:
    spec:
      restartPolicy: Never
      containers:
        - name: migrate
          image: "{{ .Values.image.registry }}/{{ .Values.image.repository }}:{{ .Values.image.tag }}"
          command: ["php", "artisan", "migrate", "--force"]
          envFrom:
            - configMapRef: { name: {{ .Release.Name }}-config }
            - secretRef: { name: {{ .Values.secrets.envFrom }} }
```

Tourne uniquement avant un upgrade, supprime le pod une fois fini.

---

## Backup automatique

Voir [velero.md](velero.md) pour le backup cluster complet.
Pour un dump MySQL seul (CronJob) :

```yaml
# apps/kubequest/charts/laravel-app/templates/backup-cronjob.yaml
apiVersion: batch/v1
kind: CronJob
metadata:
  name: mysql-backup
spec:
  schedule: {{ .Values.backup.schedule }}        # "0 2 * * *" = chaque nuit 2h
  jobTemplate:
    spec:
      template:
        spec:
          restartPolicy: OnFailure
          containers:
            - name: mysqldump
              image: bitnami/mysql:8.0
              command:
                - /bin/sh
                - -c
                - |
                  DATE=$(date +%Y%m%d-%H%M%S)
                  mysqldump -h kubequest-mysql \
                    -u root -p"$MYSQL_ROOT_PASSWORD" \
                    --all-databases --single-transaction \
                    | gzip > /backup/kubequest-$DATE.sql.gz
                  # Nettoie les backups plus vieux que N jours
                  find /backup -name "kubequest-*.sql.gz" -mtime +{{ .Values.backup.retention }} -delete
              env:
                - name: MYSQL_ROOT_PASSWORD
                  valueFrom:
                    secretKeyRef:
                      name: mysql-credentials
                      key: mysql-root-password
              volumeMounts:
                - name: backup
                  mountPath: /backup
          volumes:
            - name: backup
              persistentVolumeClaim:
                claimName: mysql-backup
---
apiVersion: v1
kind: PersistentVolumeClaim
metadata:
  name: mysql-backup
spec:
  accessModes: ["ReadWriteOnce"]
  storageClassName: oci-bv
  resources:
    requests: { storage: 20Gi }
```

---

## Debug MySQL

```bash
# Connexion au pod MySQL
kubectl exec -it -n kubequest kubequest-mysql-0 -- bash
mysql -u root -p  # Entrer le password du Secret

# Requetes rapides
kubectl exec -n kubequest kubequest-mysql-0 -- \
  mysql -u root -p"$(kubectl get secret -n kubequest mysql-credentials -o jsonpath='{.data.mysql-root-password}' | base64 -d)" \
  -e "SHOW DATABASES;"

# Logs
kubectl logs -n kubequest kubequest-mysql-0
```

---

## Question de verification

> 1. Pourquoi un `StatefulSet` et pas un `Deployment` pour MySQL ?
> 2. Que se passe-t-il si le pod MySQL est supprime ? Les donnees sont-elles perdues ?
> 3. Pourquoi on separe `mysql-root-password` et `mysql-password` (laravel) ?

(Reponses : 1. StatefulSet garantit un nom stable (kubequest-mysql-0), un DNS stable, et le meme PVC lors du redemarrage. Deployment cree des pods avec noms aleatoires. 2. Non : le PVC survit au pod. Le nouveau pod se rattache au meme volume. 3. Principe du moindre privilege : root peut tout faire, laravel ne peut que lire/ecrire dans sa base. Si le mot de passe laravel fuite, root reste safe.)
