# Optimisation CPU Xeon E5 v3/v4

## Objectif

Ce guide définit une méthode mesurable pour optimiser l'inférence CPU de llama.cpp sur les systèmes bi-socket Xeon E5 v3 et v4, avec mémoire DDR4 et NUMA. L'objectif initial est d'atteindre 10 tokens générés utiles par seconde sur la charge mono-requête retenue, sans sacrifier la qualité, la stabilité ni la compatibilité avec llama.cpp en amont.

Le fork vise les CPU Xeon E5 v3/v4 et les modèles déjà pris en charge par llama.cpp, pas un seul modèle ou une seule architecture de réseau. Les optimisations commenceront par la configuration et le placement mémoire. Une modification du code ggml ne sera proposée qu'après avoir identifié, avec un benchmark reproductible, un goulot d'étranglement précis que la configuration existante ne permet pas de corriger.

## Ce que le projet est — et n'est pas

- Un fork expérimental, ciblé sur le CPU et les systèmes NUMA à deux sockets.
- Un ensemble de mesures, de scripts et de réglages documentés, comparés au même commit amont.
- Une contribution à conserver seulement si elle apporte un gain répété sur la machine cible et n'introduit pas de régression injustifiée ailleurs.
- Pas une promesse de débit. Une estimation fondée sur la bande passante théorique n'est pas un résultat de benchmark.
- Pas un moteur indépendant réécrit depuis zéro : le fork doit rester synchronisable avec `ggml-org/llama.cpp`.

## Machine de référence observée

Inventaire effectué dans le LXC le 22 décembre 2026. Ces valeurs décrivent les ressources visibles du conteneur; elles ne remplacent pas la configuration du nœud Proxmox ni les caractéristiques SPD des barrettes.

| Propriété | Valeur observée |
| --- | --- |
| Virtualisation | LXC |
| Système | Ubuntu 26.04 |
| CPU exposé | 2 sockets Intel Xeon E5-2630 v3 |
| Cœurs / threads | 8 cœurs par socket, SMT actif : 16 cœurs physiques et 32 CPU logiques |
| Topologie NUMA | 2 nœuds, chacun exposant 8 cœurs physiques et leurs threads SMT; distances locales/distantes : 10/21 |
| ISA utile | AVX2, FMA et F16C disponibles |
| Mémoire visible | environ 242 Gio |
| Limites cgroup visibles | aucun plafond CPU ou mémoire; CPU 0-31 et nœuds mémoire 0-1 autorisés |
| Espace libre sur `/` | environ 55 Gio lors de l'inventaire |
| Outils de build | GCC 15.2, CMake 4.2, Ninja 1.13 |

La fréquence mémoire n'est pas une constante du projet. Elle dépend du CPU installé, des barrettes, de leur population, du BIOS et de la configuration de la plateforme; mesurer ou relever sa valeur effective pour chaque machine. La bande passante théorique se calcule avec les canaux mémoire réellement actifs et le taux de transfert effectif observé : `sockets × canaux actifs par socket × MT/s × octets par transfert`. Les estimations initiales de 118 Go/s en pic et 75 Go/s effectifs sont des hypothèses fournies pour la configuration actuelle, non des valeurs cibles ni des mesures soutenues. Un changement de processeur ou de mémoire invalide ces hypothèses et requiert un nouvel inventaire.

## Modèles de validation et cible

### Modèle local de validation

Le fichier `GLM-5.3-Flash-CYBER-Q4_K_M-MTP.gguf` déjà présent sur la machine permet des vérifications locales sans nouveau téléchargement :

- taille observée : 195 512 877 856 octets, soit environ 182,1 Gio;
- quantification Q4_K_M avec tête MTP intégrée;
- modèle MoE annoncé à environ 321 milliards de paramètres;
- architecture GGUF `glm5-next`, prise en charge par le commit de départ du fork.

Ce GGUF sert uniquement de modèle de validation disponible sur place; il ne définit pas les optimisations ni la compatibilité du projet. Sa fiche et ses commandes d'exemple sont sur [Hugging Face](https://huggingface.co/SyndicateLabs/GLM-5.3-Flash-CYBERSECURITY-GGUF). MTP doit être activé explicitement avec `--spec-type draft-mtp`.

### Cible d'évaluation prévue

DeepSeek V4.1 Flash 1214 est le modèle prévu pour les essais de charge large lorsque les poids seront disponibles localement. Le tableau fourni par l'utilisateur indique environ 506,9 Go de GGUF au total pour le quant choisi, avec Engram sur SSD. Il n'est pas téléchargé dans le cadre de cette préparation. Le système de fichiers `/` n'avait qu'environ 55 Gio libres lors de l'inventaire; il faudra choisir ou préparer un stockage adapté avant toute acquisition.

La compatibilité visée reste l'ensemble des modèles pris en charge par llama.cpp, avec une couverture de tests représentative quand les modèles et les ressources sont disponibles. La présence d'un modèle local ne prouve pas à elle seule une compatibilité générale.

Le débit d'environ 2,7 tokens/s en CLI est un résultat antérieur communiqué par l'utilisateur. Il est conservé comme contexte historique et ne sera pas relancé comme benchmark de référence. Ce résultat CLI ne constitue pas une référence pour le serveur. Les estimations de 15–20 tokens/s sont un objectif à vérifier, pas une garantie. Bande passante mémoire, trafic réel des poids, routage MoE, taille du contexte, quantification, cache, MTP et coût de vérification influencent tous le résultat.

La cible du projet est `llama-server`, pour un seul utilisateur et un seul emplacement de requête actif (`--parallel 1`). Le débit serveur de départ reste à mesurer avec un protocole dédié; il ne faut pas le déduire du résultat CLI.

## État initial du fork

- `origin` : `https://github.com/Largog10/xeonllama.cpp.git`
- `upstream` : `https://github.com/ggml-org/llama.cpp.git`
- branche initiale : `master`
- commit de départ : `63cce872ae6c8e365c98fd04a39d48d7e88c8366`
- à ce commit, le fork est identique à la branche `master` amont.

Le build de référence est gardé hors des sources, dans `/opt/xeonllama-build`. La première compilation utilisait le défaut CMake (CUDA désactivé); la commande reproductible ci-dessous rend maintenant ce choix explicite :

```bash
cmake -S /opt/xeonllama.cpp -B /opt/xeonllama-build -G Ninja \
  -DCMAKE_BUILD_TYPE=Release \
  -DGGML_NATIVE=ON \
  -DGGML_OPENMP=ON \
  -DGGML_CUDA=OFF \
  -DLLAMA_BUILD_TESTS=OFF \
  -DLLAMA_BUILD_EXAMPLES=OFF \
  -DLLAMA_BUILD_APP=OFF
cmake --build /opt/xeonllama-build --parallel 8
```

Cette configuration a compilé `llama-cli`, `llama-server` et `llama-bench`. `GGML_NATIVE=ON` produit un binaire spécifique au CPU visible pendant la compilation; ne pas redistribuer ce binaire comme build générique.

## Ordre de travail

1. Établir la configuration serveur de référence au commit amont non modifié, avec un seul slot.
2. Séparer le traitement du prompt (PP), le délai avant le premier token et la génération (TG), puis mesurer le mode standard et MTP séparément.
3. Chercher les meilleurs réglages de threads, NUMA, affinité et cache sans modifier le code.
4. Mesurer la bande passante mémoire soutenue et vérifier la configuration réelle des canaux sur l'hôte.
5. Si un goulot d'étranglement reste établi, isoler une optimisation C++ minimale et comparer le même protocole avant/après.
6. Rejouer les tests de correction, de qualité et de performance, puis documenter les résultats et les limites.

Le protocole détaillé, les commandes de départ et les champs à consigner sont dans [benchmark-protocol.md](./benchmark-protocol.md).

Lire aussi la [note d'architecture](./architecture.md) pour le modèle mental du projet, les [pistes d'optimisation](./optimization-notes.md) et la [feuille de route vers 10 tokens/s](./roadmap-10tps.md) avant de reprendre une investigation.

Pour lancer directement le serveur optimisé (mode `fast` par défaut, compatible avec tous les modèles GGUF) :

```bash
/opt/xeonllama.cpp/scripts/xeon-e5/start-server.sh
```

## Principes de publication

- Garder les modèles, fichiers GGUF, builds, caches et journaux de mesures hors du dépôt.
- Ne jamais pousser de données de modèle ou de secrets GitHub.
- Garder des changements petits et révisables; conserver l'historique amont et expliquer les divergences.
- Publier les commandes, le commit testé, les paramètres, les conditions froides/chaudes et les écarts entre répétitions.
- Ne modifier ni le conteneur ni le nœud Proxmox sur la base d'une hypothèse non mesurée.
