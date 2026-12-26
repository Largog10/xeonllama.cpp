# Protocole de benchmark Xeon E5

Ce protocole sert à comparer les résultats dans le temps. Il privilégie les outils déjà fournis par llama.cpp et évite de confondre débit de génération, traitement du prompt et spéculation MTP.

## Précautions

- Utiliser un contexte court pour les essais de débit; le modèle annonce un contexte maximal de 1 048 576 tokens, mais ce n'est pas une valeur raisonnable à allouer par défaut sur cette machine.
- Le GGUF de référence occupe environ 182 Gio. Le premier accès peut être limité par le SSD; ne pas mélanger le temps de chargement à un débit TG mesuré après chargement.
- Laisser au moins une répétition de chauffe, puis effectuer plusieurs répétitions mesurées. Un balayage rapide identifie une tendance, pas un résultat définitif.
- Une politique NUMA différente peut changer le placement des pages du modèle. Consigner la politique, l'affinité CPU et l'ordre des essais.
- Ne pas vider le cache page du système pendant que d'autres services l'utilisent. Si une comparaison froide est nécessaire, la faire explicitement et séparément.
- Ne pas lancer deux essais sur le même modèle simultanément : ils se disputeraient la mémoire et la bande passante.
- La commande `llama-bench` standard ne valide pas à elle seule le chemin MTP. Tester MTP à part et comparer la qualité du texte.

## Vérification de l'environnement

Avant chaque série, conserver au minimum :

```bash
date -Is
git -C /opt/xeonllama.cpp rev-parse HEAD
lscpu
numactl -H
free -h
df -h /opt
grep -E 'MemTotal|MemAvailable|HugePages_Total|Hugepagesize' /proc/meminfo
```

Consigner aussi le modèle exact et sa taille (`stat -c '%n %s' "$MODEL"`), les options CMake, les options d'exécution, les tâches concurrentes et l'état froid/chaud des fichiers de modèle.

## Build CPU de référence

Le build et les résultats restent en dehors du checkout :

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

`GGML_NATIVE=ON` convient au build de diagnostic sur les Xeon visibles ici. Une comparaison portable devra également documenter un build sans cette option.

## Référence CLI déjà fournie

L'utilisateur a communiqué un résultat antérieur d'environ **2,7 tokens/s en CLI** pour ce modèle. Conserver cette valeur comme donnée historique; ne pas relancer la CLI dans le seul but de recréer cette référence. Elle n'est pas directement comparable au serveur, car le chemin d'exécution et le protocole de mesure diffèrent.

## Référence serveur à établir

La comparaison de performance de ce projet se fait avec `llama-server`, sur une seule instance et un seul slot actif (`--parallel 1`). Garder le même prompt, le même contexte, le même nombre de tokens générés, la même quantification et les mêmes options entre builds.

Suivre le [guide de déploiement serveur](./server-deployment.md) pour lancer le service. Pour les essais de génération, envoyer une requête locale avec un prompt fixe et mesurer le débit de sortie utile; séparer le temps de chargement, le temps avant le premier token, le traitement du prompt et le décodage. Utiliser au moins trois répétitions mesurées après une chauffe. Si les résultats bruts sont conservés comme preuve du projet, les ajouter sous `docs/xeon-e5/benchmarks/` après vérification des secrets et chemins sensibles.

Commencer la recherche de réglages serveur en ne changeant qu'une variable à la fois :

1. nombre de threads autour du meilleur résultat;
2. politique `--numa` et affinité explicite si utile;
3. `--threads` séparé de `--threads-batch`;
4. contexte court puis contexte représentatif de l'usage réel;
5. mode de chargement/cache, sans mélanger mesures froides et chaudes.

Le mode NUMA par défaut de llama.cpp est désactivé. Ne présumer ni qu'il est toujours moins bon, ni qu'il faut toujours activer `distribute`.

La commande `llama-bench` peut servir à isoler le décodage CPU ou le traitement du prompt, mais elle ne remplace pas le benchmark applicatif serveur et ne valide pas à elle seule le comportement en production.

## MTP et mesure serveur

Le fichier du modèle contient une tête MTP, et le README amont du modèle donne `--spec-type draft-mtp` comme activation. Effectuer un test MTP séparé avec un prompt fixe, un contexte plafonné et une longueur de sortie identique au test standard. Archiver la commande complète ainsi que le journal, notamment les tokens proposés/acceptés si le serveur les expose.

Comparer :

- le même prompt, le même contexte et les mêmes limites de génération;
- le même serveur configuré avec `--parallel 1`;
- le débit de génération utile en tokens/s, sans le confondre avec les tokens candidats;
- le délai avant le premier token, si l'application le mesure;
- la qualité et la cohérence de la sortie;
- le mode standard contre MTP activé, sur plusieurs essais.

Ne pas considérer un multiplicateur MTP théorique comme gain observé. L'acceptation varie selon le modèle, le prompt et le coût de vérification sur le CPU.

## Mesurer la bande passante mémoire

La fréquence mémoire dépend du CPU, des DIMM, de leur population, du BIOS et de la plateforme; ne pas figer une valeur DDR4-1866 dans les scripts ou les hypothèses du projet. Relever le taux de transfert effectif et le nombre de canaux actifs pour chaque configuration, idéalement depuis l'hôte Proxmox. La bande passante de pointe est une estimation calculée à partir des canaux réellement actifs et du taux réellement observé; elle n'est pas le débit soutenu.

Avant d'utiliser les 75 Go/s de l'estimation initiale dans une conclusion, mesurer la bande passante soutenue avec un outil adapté (par exemple STREAM ou Intel PCM) sur la machine hôte, en tenant compte du placement NUMA. Documenter l'outil, sa version, la taille du jeu de données et les résultats par nœud quand ils sont disponibles. Refaire l'inventaire après chaque changement de CPU ou de mémoire.

Une mesure STREAM synthétique ne garantit pas que la génération atteindra la même bande passante : le routage MoE et l'accès aux poids experts influencent le trafic réel. Si possible, relever en parallèle les compteurs mémoire du contrôleur et les fréquences CPU durant TG.

## Profilage CPU sur l'hôte Proxmox

Le profilage du processus du LXC doit être lancé depuis l'hôte Proxmox, où le PID du processus est visible. Garder le LXC non privilégié; ne pas modifier `perf_event_paranoid`, les capacités du conteneur ou le noyau pour contourner un refus. Le paquet `linux-perf` disponible dans les dépôts Debian a une version différente du noyau PVE utilisé ici; vérifier le fonctionnement des événements avant de s'appuyer sur les données. Un échec de permission est un résultat à signaler, pas une raison d'assouplir immédiatement la sécurité de l'hôte.

Après validation de l'outil, lancer une génération chaude à la fois et prendre d'abord une mesure légère de 60 secondes sur le PID hôte de `llama-server`:

```bash
pgrep -af llama-server
perf stat -p PID \
  -e task-clock,cycles,instructions,cache-misses,context-switches,page-faults \
  -- sleep 60
```

Remplacer `PID` par le PID hôte exact. Pendant la capture, envoyer des requêtes séquentielles au serveur afin que la fenêtre couvre le décodage. `cache-misses` mesure les événements de cache disponibles, pas directement la bande passante DRAM. Ne pas lancer deux charges en même temps.

Si les compteurs suggèrent une limitation CPU, faire ensuite un échantillonnage court, moins prioritaire que la mesure de débit:

```bash
perf record -F 49 -g -p PID -o /tmp/llama-perf.data -- sleep 30
perf report -i /tmp/llama-perf.data --stdio
```

Vérifier auparavant que les événements et les symboles sont disponibles. Pour le débit mémoire réel, examiner les événements IMC/uncore listés par `perf list` ou utiliser un outil hôte adapté comme Intel PCM; ne pas présenter un simple compteur `cache-misses` comme mesure de Go/s. Toute installation de paquet ou modification globale de l'hôte nécessite l'accord explicite de l'utilisateur et doit être documentée avec son retour arrière.

## Résultats

Pour chaque résultat conservé, noter :

| Champ | Valeur à conserver |
| --- | --- |
| Date et commit | date ISO, SHA du code et état du checkout |
| Build | compilateur, version, CMake, options de configuration |
| Machine | sockets, cœurs, threads, NUMA, mémoire et limites cgroup |
| Modèle | nom, taille en octets, quantification, révision du modèle |
| Charge | PP/TG, prompt, contexte, tokens générés, répétitions |
| Runtime | threads, threads-batch, affinité, NUMA, mmap/lazy, cache |
| Résultat | moyenne, écart-type, unités et journaux bruts |
| Conditions | chargement froid/chaud, température/fréquence, tâches concurrentes |

Les builds, modèles et caches restent hors du dépôt. Les résultats bruts retenus comme preuve du projet sont stockés sous `docs/xeon-e5/benchmarks/`; documenter les conditions et vérifier l'absence de secrets avant de les ajouter.
