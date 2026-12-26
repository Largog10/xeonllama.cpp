# Architecture et modèle de performance

Cette note donne le modèle mental du fork pour que les futurs contributeurs puissent reprendre le travail sans relire tout l'historique. Elle décrit les frontières du projet et les invariants à préserver; elle ne documente pas chaque détail interne de llama.cpp.

## Mission

- Optimiser l'inférence CPU de llama.cpp sur des serveurs à deux sockets Intel Xeon E5 v3/v4 et mémoire NUMA.
- Servir une requête à la fois avec `llama-server` (`--parallel 1`).
- Viser initialement 10 tokens générés utiles par seconde pour une charge définie et reproductible. Ce chiffre est un objectif, pas un résultat déjà atteint ni une promesse.
- Préserver autant que possible la compatibilité des modèles et les interfaces de llama.cpp en amont. Le fork n'est pas une implémentation réservée à GLM ou à une seule architecture de modèle.

## Frontières entre projet, environnement et modèles

### Dépôt source

Le dépôt `/opt/xeonllama.cpp` est le checkout de travail du fork. `origin` pointe vers le fork GitHub et `upstream` vers `ggml-org/llama.cpp`. Garder les changements ciblés et synchronisables; commencer par exploiter les réglages et les mécanismes déjà présents en amont avant de modifier les noyaux ggml.

### Build

Les builds se trouvent hors du checkout, dans `/opt/xeonllama-build`. La configuration de référence observée est Linux x86-64, GCC, Release, `GGML_NATIVE=ON`, OpenMP activé et `GGML_CUDA=OFF`. `GGML_NATIVE` cible les capacités du CPU ayant servi à compiler; ce binaire ne doit pas être considéré comme portable vers un autre processeur.

Le chemin du modèle et la configuration système sont propres à la machine; les poids et builds restent hors du dépôt. Les résultats bruts sélectionnés comme preuves du projet peuvent être conservés dans [`benchmarks/`](./benchmarks/), avec leurs conditions de mesure et après vérification des secrets.

### Serveur

Le chemin de mesure applicatif principal est le serveur HTTP `llama-server`, lié en local pour les essais initiaux, avec un slot et une requête active à la fois. Distinguer quatre coûts :

1. chargement du modèle et lecture des poids;
2. traitement du prompt (prompt processing, PP);
3. délai jusqu'au premier token;
4. génération (token generation, TG).

Un débit mesuré en CLI ou par `llama-bench` aide à isoler certains coûts, mais ne remplace pas un essai du serveur. De même, un benchmark sur une seule quantification ou un seul modèle ne prouve pas une compatibilité ou une accélération générale.

## Modèles et couverture

- Le fichier GLM-5.3-Flash-CYBER local est un modèle de validation disponible immédiatement. Il sert à vérifier le chargement, l'API serveur et les hypothèses spécifiques au GGUF présent; il ne définit pas la portée du moteur.
- DeepSeek V4.1 Flash 1214 est prévu pour une évaluation de grande charge après agrandissement du stockage LXC par l'utilisateur. Ne pas télécharger le modèle avant cette étape.
- La portée de compatibilité est celle de llama.cpp en amont. Tester au moins des modèles représentatifs de différentes architectures quand les poids sont disponibles; présenter explicitement les modèles testés et les limites.
- MTP est une méthode de décodage facultative, prise en charge uniquement quand le modèle et le backend la permettent. Mesurer le chemin standard et le chemin MTP séparément, en comptant les tokens de sortie acceptés, pas les candidats proposés.

## Modèle de performance

Le débit de génération résulte de l'interaction entre le calcul, la hiérarchie mémoire, le placement NUMA, le nombre de threads, la quantification, le routage éventuel des experts, le contexte et le décodage spéculatif. Un modèle à grand nombre de paramètres totaux n'implique pas que tous ces paramètres soient lus à chaque token; inversement, le trafic des experts activés et les autres tenseurs peuvent être déterminants.

Pour une mémoire multi-canal, une approximation du plafond théorique est :

```text
bande passante crête (octets/s)
  = sockets
  x canaux mémoire actifs par socket
  x taux de transfert effectif (transferts/s)
  x octets par transfert
```

Cette formule n'est valide qu'avec les canaux et le taux effectifs de la configuration mesurée. La fréquence/taux mémoire n'est pas fixé par ce projet : il change avec le processeur, les DIMM, leur population, le BIOS et la plateforme. Une estimation de pointe n'est ni une mesure STREAM, ni la bande passante réellement utilisée par llama.cpp.

Le CPU de référence actuellement exposé est un Xeon E5-2630 v3 avec AVX2, FMA et F16C. Les résultats obtenus ici ne valident pas automatiquement E5 v4; retester sur v4 lorsque le matériel est accessible. Ne pas activer d'instructions absentes du CPU cible et distinguer un build `GGML_NATIVE` d'un build portable.

## Boucle d'optimisation

1. Capturer l'environnement, le commit, le build et la charge.
2. Mesurer une requête serveur avec `--parallel 1`, un modèle et un prompt fixes.
3. Formuler une hypothèse causale et changer un paramètre à la fois.
4. Refaire des répétitions dans des conditions comparables; conserver les sorties brutes hors dépôt.
5. Si un réglage existant corrige le problème, documenter son usage sans ajouter de code.
6. Si un noyau ou une structure interne est le goulot établi, faire un changement minimal, vérifier la qualité et comparer aux modèles de couverture possibles.
7. Ne retenir un gain que s'il est reproductible et utile pour la charge visée, sans régression de correction ou de compatibilité non acceptée.

Les détails opérationnels sont dans le [protocole de benchmark](./benchmark-protocol.md). L'état des hypothèses et des essais est suivi dans les [notes d'optimisation](./optimization-notes.md).
