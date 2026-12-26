# Déploiement llama-server mono-utilisateur

## Objectif

Décrire le point de départ pour servir un modèle pris en charge par llama.cpp sur un serveur Xeon E5 v3/v4. La cible initiale est une instance CPU, accessible localement, avec un seul emplacement de requête actif. Cette page ne fixe pas encore de réglage optimal de threads, de NUMA ou de contexte : ces valeurs doivent être validées sur la charge réelle.

## Pré-requis

- Build Release de llama.cpp dans `/opt/xeonllama-build`, configuré avec `-DGGML_CUDA=OFF`.
- Un modèle GGUF pris en charge par llama.cpp, sélectionné explicitement pour le test.
- Espace mémoire suffisant pour le modèle, le cache de contexte, les autres services et le système.

Le GLM-5.3-Flash-CYBER déjà présent sur cette machine peut servir aux tests de validation initiaux; il n'est pas le modèle cible. DeepSeek V4.1 Flash 1214 est prévu pour les essais de charge large plus tard, mais ses poids ne doivent pas être téléchargés avant d'avoir choisi un stockage suffisant. Tout modèle très volumineux peut générer un important volume d'I/O au chargement; ne pas lancer plusieurs chargements simultanés.

## Lancement de référence

Choisir `CTX` selon la taille de prompt et de réponse attendue. Choisir `THREADS` à partir de mesures, pas en supposant que 32 threads logiques seront toujours plus rapides que 16 cœurs physiques.

```bash
MODEL=/path/to/model.gguf
THREADS=16
CTX=4096

/opt/xeonllama-build/bin/llama-server \
  --model "$MODEL" \
  --host 127.0.0.1 \
  --port 8080 \
  --parallel 1 \
  --ctx-size "$CTX" \
  --threads "$THREADS" \
  --jinja
```

`MODEL` doit pointer vers un GGUF local pris en charge. `THREADS=16` (un thread par cœur physique visible) et `CTX=4096` sont des valeurs initiales explicites pour les essais, pas des réglages certifiés pour la production. Vérifier la mémoire et le journal de démarrage; ajuster ensuite une seule variable à la fois.

Le serveur reste lié à `127.0.0.1` dans cet exemple. Pour permettre un accès depuis le réseau, définir l'adresse d'écoute et les contrôles d'accès selon l'architecture de déploiement, puis valider firewall et authentification. Ne pas exposer un endpoint sans protection sur la seule base de la présence d'un firewall.

## Un seul utilisateur à la fois

`--parallel 1` configure un seul slot de requête côté serveur. Les connexions supplémentaires ne créent pas de capacité de calcul parallèle; leur traitement dépend de la file d'attente et des limites du serveur. Vérifier le comportement attendu avec le client réel avant de déclarer l'instance prête.

Ne pas confondre « un slot » avec une authentification mono-utilisateur : la restriction d'accès réseau reste un contrôle distinct. Le serveur llama.cpp sait fournir plusieurs API et fonctionnalités; ce projet choisit volontairement un slot pour isoler les performances d'une requête à la fois.

## Mode MTP

Si le modèle testé contient une tête MTP prise en charge, ajouter `--spec-type draft-mtp` à la commande pour la série MTP. Comparer les deux modes avec le même prompt, le même contexte, le même nombre de tokens demandés et `--parallel 1`. Vérifier dans les journaux que MTP est effectivement activé; comparer le débit utile et la qualité des sorties. Ne pas traiter les tokens proposés par le décodeur spéculatif comme des tokens générés par seconde.

## Vérifications avant usage

1. Confirmer dans le journal que le modèle attendu et les options sont chargés.
2. Vérifier que le service écoute seulement sur l'adresse prévue.
3. Envoyer une courte requête de test via l'API server, puis confirmer qu'une deuxième requête n'est pas traitée en parallèle.
4. Relever le contexte effectivement accordé par slot, la mémoire consommée et les temps de réponse.
5. Effectuer les essais de débit selon le [protocole de benchmark](./benchmark-protocol.md).

Ces étapes établissent une configuration de départ; elles ne constituent pas encore une unité systemd, une politique d'authentification ou un profil de production. Ceux-ci seront définis après validation des besoins réseau et des mesures.
