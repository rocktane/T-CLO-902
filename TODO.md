# KubeQuest - TODO

## Infrastructure

- [ ] Provisionner les 4 VMs AWS avec Terraform (kube-1, kube-2, ingress, monitoring)
- [ ] Installer et configurer le cluster Kubernetes (k3s ou kubeadm)
- [ ] Configurer le load balancer (VM ingress) pour router le trafic vers le cluster
- [ ] Déployer le Kubernetes Dashboard
- [ ] Mettre en place le monitoring (Prometheus + Grafana sur VM monitoring)
- [ ] Mettre en place le logging centralisé (Loki + Promtail)
- [ ] Configurer GitOps (ArgoCD ou Flux) pour le déploiement continu

## Application

- [ ] Créer le Helm chart pour l'application Laravel + MySQL
- [ ] Créer le repo GitOps avec les manifestes de déploiement
- [ ] Automatiser le déploiement de l'application via GitOps
- [ ] Configurer les values Helm par environnement (values-dev.yaml, values-prod.yaml)

## Best Practices Kubernetes

- [ ] Définir les resources requests/limits sur tous les pods
- [ ] Gérer les secrets de manière sécurisée (Sealed Secrets ou External Secrets)
- [ ] Appliquer des labels et annotations cohérents sur toutes les ressources
- [ ] Configurer la redondance (replicas, PodDisruptionBudget)
- [ ] Mettre en place le stockage persistant (PersistentVolumes pour MySQL)
- [ ] Configurer les backups de la base de données

## Sécurité

- [ ] Implémenter un validating webhook avec OPA/Gatekeeper
- [ ] Configurer l'authentification avec Dex + OAuth2-proxy
- [ ] Restreindre les permissions RBAC

## Delivery & Defense

- [ ] Préparer la documentation technique
- [ ] Préparer la soutenance

## Bonus

- [ ] cert-manager : gestion automatique des certificats TLS (Let's Encrypt)
- [ ] ArgoCD : interface GitOps avec synchronisation automatique
- [ ] kube-rbac-proxy : sécuriser les endpoints metrics
- [ ] Helm security : signer et vérifier les charts
- [ ] Network Policies : isoler le trafic réseau entre namespaces/pods
- [ ] Images légères : utiliser des images distroless ou Alpine
- [ ] Zero-downtime deployments : rolling updates, readiness/liveness probes
- [ ] Private registry : déployer un registry privé dans le cluster
