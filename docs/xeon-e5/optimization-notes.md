# Pistes d'optimisation et journal de recherche

Ce fichier conserve les hypothèses, leur ordre de priorité et les résultats vérifiés. Une piste n'est pas un gain; ne la présenter comme acquise qu'après mesure reproductible. Ajouter les nouveaux essais ici avec le commit, la machine, le modèle, la charge et le résultat.

## Objectif courant

Atteindre initialement **10 tokens générés utiles par seconde** pour une requête serveur à la fois, sans baisse inacceptable de qualité ni régression importante de compatibilité.

- Résultat historique communiqué par l'utilisateur : environ 2,7 tokens/s en CLI sur son modèle, avec des conditions qui ne sont pas entièrement documentées.
- Ce résultat n'est pas à refaire pour la CLI et ne constitue pas le baseline du serveur.
- Le GLM-5.3-Flash-CYBER local est une fixture de validation pratique.
- DeepSeek V4.1 Flash 1214 est la cible de charge large ultérieure; son téléchargement est différé jusqu'à l'agrandissement du stockage LXC.
- La référence serveur standard est maintenant mesurée à 3,42 tokens/s en régime chaud avec 16 threads, sur le GLM local et un contexte de 2048 tokens. Ce résultat ne valide ni l'objectif de 10 tokens/s ni les performances du modèle DeepSeek prévu.
- Après le redémarrage de Proxmox sur le noyau `7.0.14-36-pve`, une vérification serveur donne 3,00 tokens/s sur ses deux dernières répétitions chaudes; elle a été faite sous une charge hôte variable et ne remplace pas un profilage causal.
- Le profilage d'une nouvelle série chaude donne 2,930-2,935 tokens/s. Pendant le décodage, le processus utilise environ 15,8 coeurs, avec zéro faute majeure observée et environ 17,7-24,6 milliers de fautes mineures par seconde. Les compteurs IMC hôte indiquent environ 34,75 Gio/s en lecture et 1,24 Gio/s en écriture sur les fenêtres stables; ils agrègent toutes les activités de l'hôte et ne prouvent pas à eux seuls une saturation mémoire.

## Diagnostic du profil CPU et mémoire

### Ce que les mesures établissent

Le serveur a généré 96 tokens par réponse à environ 2,93 tokens/s, avec `--threads 16` sur les 16 coeurs physiques visibles. `perf stat` a observé environ 15,8 CPU utilisés pendant la génération. Ce n'est donc pas une mesure montrant que llama.cpp n'utilise qu'un quart des coeurs physiques; les 32 processeurs logiques incluent le SMT, et les 16 threads consomment pratiquement un coeur physique chacun.

Sur neuf intervalles IMC stables d'environ 10 secondes, les compteurs agrégés de l'hôte donnent une moyenne de 35 582 MiB/s en lecture et 1 275 MiB/s en écriture, soit environ 37,31 GB/s lus, 1,34 GB/s écrits et 38,65 GB/s au total. Ces compteurs `perf stat -a` ne distinguent pas llama-server des autres tâches de l'hôte. Le [manuel Intel des compteurs uncore E5/E7 v3](https://cdrdv2-public.intel.com/671052/331051-intel-xeon-processor-e5-e7-v3-uncore.pdf) définit `IMC:CAS_COUNT.RD * 64` comme estimation des octets lus; les compteurs sont donc utiles pour le débit DRAM total, mais pas pour attribuer ce débit à un processus.

Intel spécifie jusqu'à 59 GB/s par processeur E5-2630 v3, soit un pic théorique de 118 GB/s pour deux processeurs si les huit canaux sont actifs et fonctionnent au débit pris en compte par la [fiche Intel du E5-2630 v3](https://www.intel.com/content/www/us/en/products/sku/83356/intel-xeon-processor-e52630-v3-20m-cache-2-40-ghz/specifications.html). Le total IMC observé vaut environ 33 % de ce pic. Comparé à l'estimation de 75 GB/s avancée pour la machine, il vaut environ 52 %, pas 25 %. Les 75 GB/s ne sont pas encore une mesure de bande passante soutenue; le débit réel dépend des DIMM, des canaux effectivement peuplés, du BIOS, de la fréquence mémoire et de la charge concurrente.

À débit constant par token, extrapoler le trafic IMC total actuel de 2,93 à 10 tokens/s donnerait environ 132 GB/s. Ce chiffre dépasse le pic v3 de 118 GB/s, mais ne permet pas de conclure que 10 tokens/s est impossible: le trafic mesuré comprend les autres tâches et n'est pas attribué au serveur. Il montre surtout que « remplir le reste de la bande passante » n'est pas à lui seul un plan suffisant; il faut déterminer la part propre au serveur et réduire le coût par token si le trafic du modèle est déjà dominant.

Zéro faute majeure pendant les fenêtres actives ne signale pas de pagination disque mesurable à ce moment. Les fautes mineures ne prouvent pas des accès au stockage. L'IPC de 0,73-0,81 et les compteurs génériques `cache-misses` ne suffisent pas à distinguer attente DRAM, dépendances de calcul, déquantification, latence NUMA ou synchronisation.

### AVX2 et NUMA : hypothèses, pas causes démontrées

**AVX2 est la limite SIMD de cette génération de CPU, mais son âge n'explique pas à lui seul le débit mesuré.** La fiche Intel du E5-2630 v3 indique AVX2; le [E5-2630 v4](https://www.intel.com/content/www/us/en/ark/products/series/91287/intel-xeon-processor-e5-v4-family.html) reste également une plateforme AVX2. AVX-512 n'est pas disponible par un simple réglage de compilation ni par un remplacement v3 par v4. Des noyaux AVX2 mal adaptés aux formats quantifiés peuvent coûter des cycles, mais il faut un profil d'appels et des mesures de noyaux pour l'établir. Même AVX-512 ne doublerait pas automatiquement la vitesse d'une charge limitée par DRAM.

**Un coût inter-socket est plausible, pas observé directement ici.** Avec deux sockets, un thread peut lire des pages DRAM attachées à l'autre socket; ces accès passent alors par l'interconnexion et ajoutent latence et trafic. Cela ne signifie pas que chaque octet est « trié » ou copié par les deux processeurs. Les mesures IMC globales, le faible IPC et une carte `numastat` indiquent le débit total ou la résidence des pages, pas la proportion d'accès distants. La tentative NUMA antérieure n'a pas atteint l'état prêt et ne fournit aucun résultat de génération; elle ne valide ni n'invalide cette hypothèse.

La [documentation llama.cpp pour NUMA](../../tools/completion/README.md#numa-support) décrit `--numa distribute` comme une répartition des threads sur les noeuds, et `--numa isolate` comme un confinement aux coeurs du noeud de démarrage. Ce sont des options de placement à comparer, pas des accélérations garanties. Avec un modèle d'environ 182 Gio et 256 Gio de RAM totale, un essai limité à un seul noeud pourrait manquer de capacité une fois le système et les autres allocations pris en compte; ne pas lancer `isolate` avant de vérifier la capacité NUMA disponible.

### Priorité des investigations et solutions conditionnelles

1. **Obtenir un profil d'appels pendant le décodage chaud.** Une capture `perf record` de 45 secondes, chevauchant une seule génération de 96 tokens, doit montrer si les cycles sont concentrés dans les noyaux quantifiés, le routage MoE, la synchronisation ou ailleurs. C'est l'étape préalable à toute modification ciblée de ggml.
2. **Séparer les accès mémoire locaux et distants.** Relever les compteurs IMC par instance/socket et, si disponibles sur ce processeur, les événements `mem_load_uops_l3_miss_retired.local_dram` et `.remote_dram` attachés au PID serveur. Ces événements core ne comptent pas tous les octets DRAM et ne remplacent pas les compteurs IMC; leur intérêt est de comparer l'accès local au distant.
3. **Mesurer le plafond mémoire réel.** Exécuter STREAM ou un test équivalent, d'abord par noeud puis sur les deux sockets, sans requête concurrente et avec un jeu de données supérieur au LLC. Noter la configuration DIMM, le placement NUMA, le résultat et l'occupation hôte. Cela remplace l'estimation non vérifiée de 75 GB/s par un repère mesuré.
4. **Faire un A/B serveur NUMA contrôlé.** Comparer le mode par défaut et `--numa distribute` avec mêmes binaires, modèle déjà chargé, prompt, contexte, threads, température et répétitions. Capturer simultanément le débit par socket et la génération. Ne pas vider globalement le cache de pages de l'hôte pour préparer le test.
5. **Optimiser seulement le chemin chaud identifié.** Si le profil désigne une déquantification ou un produit matrice-vecteur AVX2, comparer des changements de noyaux avec `llama-bench` et les tests de correction, puis valider le gain sur le même serveur. Si les accès distants dominent, tester d'abord l'affinité threads/pages et le placement de mémoire; ne pas réécrire les kernels pour corriger un placement NUMA.

**Conclusion provisoire :** la capture montre une génération qui occupe déjà les 16 coeurs physiques et un trafic DRAM hôte significatif, mais ni une saturation mémoire ni un défaut AVX2 précis. L'hypothèse la plus importante à trancher est la part du trafic attribuable au serveur et sa localité NUMA. Le profil d'appels et les compteurs locaux/distants fourniront la prochaine preuve causale; une mesure de bande passante soutenue donnera le plafond pratique. Toute revendication de gain vers 10 tokens/s doit ensuite être vérifiée sur le même workload serveur, et non déduite d'un pic théorique ou d'un microbenchmark.

## État de départ vérifié

- Fork cloné de `ggml-org/llama.cpp`, branche `master`, commit `63cce872ae6c8e365c98fd04a39d48d7e88c8366`; fork identique à l'amont à ce commit.
- Hôte visible dans le LXC : 2 sockets Xeon E5-2630 v3, 16 cœurs physiques, 32 CPU logiques, 2 nœuds NUMA et AVX2/FMA/F16C.
- Aucun plafond cgroup CPU/RAM visible lors de l'inventaire; système de fichiers `/` avec environ 55 Gio libres à cette date.
- Build Release fonctionnel dans `/opt/xeonllama-build`, compilé avec `GGML_NATIVE=ON`, OpenMP et `GGML_CUDA=OFF`; outils `llama-cli`, `llama-server` et `llama-bench` disponibles.
- La présence des options `--parallel` et `--spec-type draft-mtp` a été confirmée dans le build.
- Une tentative de `llama-bench` sur le GGUF de 182 Gio est restée en chargement/mappage après environ 15 minutes avec forte attente I/O et sans résultat. Elle a été interrompue; aucun chiffre de cette tentative ne doit être rapporté comme performance.

## Hypothèses à tester, par ordre de priorité

### 1. Établir le comportement réel de `llama-server`

**Hypothèse :** la vitesse observée en CLI ne décrit pas nécessairement le chemin serveur; les temps PP, premier token et TG doivent être mesurés séparément.

**Essai :** lancer un seul serveur local avec `--parallel 1`; garder un prompt fixe, un contexte modéré, une longueur de sortie fixée et des répétitions séquentielles. Archiver la commande, le journal et les timings de l'API.

**Décision :** conserver la mesure standard à 16 threads comme référence serveur avant tout changement C++. Le test à 32 threads a été plus lent; l'essai NUMA n'a pas atteint l'état prêt et ne permet pas de conclusion.

### 2. Régler le nombre de threads et le SMT

**Hypothèse :** la génération peut plafonner avant 32 CPU logiques; les threads SMT ne sont pas nécessairement aussi utiles que les 16 cœurs physiques.

**Essai :** comparer autour de 8 et 16 threads, puis quelques valeurs au-dessus et en dessous, en conservant une seule requête active. Mesurer `--threads` séparément de `--threads-batch` et comparer les mêmes paramètres de contexte.

**Précaution :** des résultats avec un processus concurrencé ou un modèle froid ne sont pas comparables à une série chaude sans contention.

### 3. Placement NUMA et pages du modèle

**Hypothèse :** le placement des threads et des pages mémoire sur deux sockets peut limiter la bande passante effective ou ajouter des accès distants.

**Essai :** comparer la configuration par défaut, `--numa distribute`, `--numa isolate` lorsque pertinent, et une affinité contrôlée. Consigner le placement mémoire réel si l'hôte le permet.

**Précaution :** le comportement NUMA et le premier placement de pages peuvent dépendre du démarrage, de mmap et du cache système. Ne pas vider globalement le cache de pages sur un serveur partagé sans accord explicite.

### 4. Fréquence et bande passante de la mémoire

**Hypothèse :** le débit peut être borné par le sous-système mémoire, mais une estimation théorique seule ne prouve pas ce goulot.

**Essai :** relever le CPU et les DIMM, la fréquence/taux effectif, les canaux actifs et le placement NUMA; mesurer la bande passante soutenue depuis l'hôte Proxmox avec STREAM ou Intel PCM si disponible. Répéter l'inventaire après changement de CPU ou de mémoire.

**Précaution :** ne pas figer la plateforme à DDR4-1866. La capacité mémoire dépend du CPU installé, des DIMM et de leur population. Une bande passante synthétique ne prédit pas directement le débit MoE.

### 5. MTP sur les modèles compatibles

**Hypothèse :** MTP peut augmenter le débit utile sur GLM-5.3-Flash-CYBER si le coût CPU de vérification est inférieur au temps économisé.

**Essai :** comparer le même prompt et la même sortie avec et sans `--spec-type draft-mtp`, en vérifiant les métriques d'acceptation. Répéter sur DeepSeek seulement quand le modèle sera disponible et que son support MTP sera confirmé.

**Précaution :** ne pas compter les tokens candidats comme tokens générés ni supposer que MTP accélère tous les modèles.

### 6. Noyaux quantifiés et optimisations propres au CPU

**Hypothèse :** après réglage des threads et du NUMA, une opération CPU fréquente peut rester limitante. Les Xeon E5 v3/v4 exposent AVX2, sans AVX-512 sur la machine de référence observée.

**Essai :** profiler le serveur en régime établi; identifier les opérations et formats de tenseurs les plus coûteux; comparer le noyau courant à un changement ciblé et à des builds `GGML_NATIVE`/portables si utile.

**Précaution :** aucun noyau spécifique GLM ne doit devenir une dépendance des autres architectures. Exécuter des tests de correction et couvrir les modèles représentatifs possibles avant de généraliser.

### 7. Chargement, mmap et stockage

**Hypothèse :** le disque et les défauts de page dominent le démarrage ou un premier essai, mais ne sont pas forcément le facteur principal d'un décodage stable après chargement.

**Essai :** consigner séparément démarrage à froid/chaud, I/O, mémoire résidente et génération en régime établi. Comparer les modes de chargement uniquement sur des séries contrôlées.

**Précaution :** DeepSeek V4.1 Flash 1214 est annoncé autour de 506,9 Go pour le quant choisi; le volume `/` observé ne peut pas le contenir actuellement. Ne pas le télécharger avant l'agrandissement et la validation du stockage par l'utilisateur.

## Résultats

| Date | Commit | Modèle | Charge et options | Résultat | Statut |
| --- | --- | --- | --- | --- | --- |
| Antérieur au fork | non documenté | modèle CLI de l'utilisateur | CLI, paramètres incomplets | environ 2,7 tokens/s, rapport utilisateur | Référence historique seulement |
| 2026-12-22 | `63cce872` | GLM-5.3-Flash-CYBER Q4_K_M MTP | `llama-bench`, 64 tokens, 1 répétition, `--numa distribute` | Aucun résultat : chargement/mappage interrompu après forte attente I/O | Tentative abandonnée, ne pas comparer |
| 2026-12-22 | `63cce872` | GLM-5.3-Flash-CYBER Q4_K_M MTP, 195 512 877 856 octets | Serveur standard, `--parallel 1`, contexte 2048, `--threads 16 --threads-batch 16`, NUMA par défaut, sans MTP; prompt fixe, 96 tokens, trois répétitions chaudes | 3,405 / 3,430 / 3,421 tokens/s; médiane 3,421 tokens/s. Le traitement du prompt n'a concerné que 4 tokens après réutilisation de 12 tokens de préfixe. | Référence serveur de départ; chargement d'environ 11 minutes. Mesures brutes: [`server-baseline-threads16-hot-results.json`](./benchmarks/server-baseline-threads16-hot-results.json) |
| 2026-12-22 | `63cce872` | GLM-5.3-Flash-CYBER Q4_K_M MTP | Même requête, serveur standard, `--threads 32 --threads-batch 32`, `--parallel 1`, contexte 2048, NUMA par défaut, sans MTP; échauffement de 16 tokens puis trois répétitions de 96 tokens | 0,427 / 1,291 / 1,129 tokens/s; les répétitions sont variables et restent sous la référence chaude à 16 threads. | 32 threads ne sont pas un réglage à retenir pour cette charge. Mesures brutes: [`server-threads32-results.json`](./benchmarks/server-threads32-results.json) |
| 2026-12-22 | `63cce872` | GLM-5.3-Flash-CYBER Q4_K_M MTP | Même configuration que la référence, avec `--numa distribute` | Aucun débit mesuré. Le premier essai restait sur « Loading model » après 10 min 30 s (`read_bytes` ~15,8 Go, RSS ~30 Go). Une nouvelle tentative s'est bloquée en état d'attente I/O après 8 min 19 s (RSS ~24,1 Go; ~23,8 Go sur le nœud 0 et ~0,37 Go sur le nœud 1), sans ouvrir le port serveur. | Essais interrompus; pas de conclusion sur le débit NUMA. La tentative récente confirme un chargement problématique, pas un goulot d'inférence. Journal du premier essai: [`server-numa-distribute-threads16.log`](./benchmarks/server-numa-distribute-threads16.log) |
| 2026-12-22 | `63cce872` | GLM-5.3-Flash-CYBER Q4_K_M MTP | Vérification du baseline serveur à 16 threads, contexte 2048, `--parallel 1`; échauffement de 16 tokens puis trois réponses de 96 tokens | 0,671 tokens/s à l'échauffement; 1,296 / 3,406 / 3,429 tokens/s ensuite. Les deux dernières répétitions ont une médiane de 3,418 tokens/s. | Baseline chaud pratiquement identique à la précédente médiane de 3,421 tokens/s. La première répétition reste anormalement lente, elle est exclue de la médiane chaude. Mesures API: [`server-recheck-threads16-results.json`](./benchmarks/server-recheck-threads16-results.json) |
| 2026-12-22 | `63cce872` | GLM-5.3-Flash-CYBER Q4_K_M MTP | Même serveur standard après redémarrage de l'hôte vers `7.0.14-36-pve`, `--parallel 1`, contexte 2048, `--threads 16 --threads-batch 16`, NUMA par défaut; échauffement de 16 tokens puis trois réponses de 96 tokens | 0,713 tokens/s à l'échauffement; 1,253 / 2,984 / 3,025 tokens/s ensuite. Médiane des deux dernières répétitions: 3,005 tokens/s. Pages privées du serveur observées à ~111,3 Gio sur NUMA 0 et ~117,3 Gio sur NUMA 1. | Environ 12 % sous l'ancien baseline chaud, mais charge hôte variable (load average 17,58 / 17,33 / 11,31 observé après la série) et forte pression I/O pendant le chargement. Vérification non contrôlée; ne permet pas d'attribuer l'écart au noyau ni au placement NUMA. Le serveur a mis environ 9 minutes à écouter. Mesures: [`server-post-reboot-threads16-results.json`](./benchmarks/server-post-reboot-threads16-results.json) |
| 2026-12-22 | `63cce872` | GLM-5.3-Flash-CYBER Q4_K_M MTP | Serveur `--parallel 1`, contexte 2048, 16 threads, `--spec-type draft-mtp`; 96 tokens, un essai à froid puis une répétition chaude utilisant le préfixe en cache | 0,600 tokens/s à froid puis 2,242 tokens/s à chaud; 50/134 candidats acceptés (0,373), longueur moyenne 2,11. | MTP ne dépasse pas le baseline standard de 3,421 tokens/s. Essais affectés par une charge système élevée et variable (load average observé autour de 32); non comparables à la référence et à ne pas traiter comme conclusion ferme. Mesures: [`server-mtp-threads16-cold-results.json`](./benchmarks/server-mtp-threads16-cold-results.json), [`server-mtp-threads16-hot-results.json`](./benchmarks/server-mtp-threads16-hot-results.json) |
| 2026-12-22 | `63cce872` | GLM-5.3-Flash-CYBER Q4_K_M MTP | Même mode MTP, avec `--spec-draft-threads 1`; un essai à froid puis une répétition chaude | 0,547 tokens/s à froid puis 0,500 tokens/s à chaud; 50/134 candidats acceptés (0,373), longueur moyenne 2,11. | Ne montre aucun bénéfice du réglage à un thread draft; mêmes réserves de charge système et de comparabilité. Mesures: [`server-mtp-draft1-threads16-cold-results.json`](./benchmarks/server-mtp-draft1-threads16-cold-results.json), [`server-mtp-draft1-threads16-hot-results.json`](./benchmarks/server-mtp-draft1-threads16-hot-results.json) |
| 2026-12-23 | `63cce872` | GLM-5.3-Flash-CYBER Q4_K_M MTP | Serveur standard, `--parallel 1`, contexte 2048, 16 threads, NUMA par défaut, sans MTP; trois réponses chaudes de 96 tokens, profil CPU processus + IMC système | 2,930 / 2,935 / 2,935 tokens/s. Sur les fenêtres stables, le processus occupe environ 15,8 coeurs à 2,5 GHz, IPC 0,73-0,81, sans faute majeure; IMC hôte moyen: 34,75 Gio/s en lecture et 1,24 Gio/s en écriture. | Le CPU et la DRAM sont tous deux fortement sollicités, mais ces données ne localisent pas les cycles perdus: les compteurs IMC incluent tout l'hôte et les fautes mineures ne prouvent pas des lectures disque. Le débit mémoire est inférieur au plafond théorique évoqué, sans démontrer que l'inférence puisse l'atteindre. Prochaine mesure utile: profil d'appels pendant une génération. Données: [`server-perf-window-2-results.json`](./benchmarks/server-perf-window-2-results.json), sortie brute [`server-perf-window-2-host-output.log`](./benchmarks/server-perf-window-2-host-output.log) |
| 2026-12-22 | `63cce872` | Forme synthétique `MUL_MAT_ID` Q4_K, `K=1024`, `cne1=1`, lot 1 | Microbenchmark standard/repack/tiled, 8 threads, minimum de 5 timings; référence complète sans prélecture | 0,049 / 0,068 / 0,010 TF/s respectivement; erreurs numériques sous `4,6e-05`. | Le repack est le meilleur des trois chemins sur cette forme; le tiled est inadapté à une seule ligne d'expert. Journal: [`test-tiled-mulmat-release-baseline.log`](./benchmarks/test-tiled-mulmat-release-baseline.log) |
| 2026-12-22 | `63cce872` | Même forme synthétique Q4_K | Essai temporaire de prélecture logicielle T0 de deux blocs en avance; puis reconstruction de contrôle sans prélecture | Essai: 0,040 / 0,049 / 0,006 TF/s. Contrôle sans prélecture: 0,046 / 0,062 / 0,009 TF/s. Les valeurs des trois chemins varient entre exécutions; aucune série serveur n'a été faite. | Aucun gain reproductible démontré; prélecture retirée. Ne pas attribuer l'écart à la seule prélecture sans répétitions contrôlées. Journaux: [`test-tiled-mulmat-prefetch.log`](./benchmarks/test-tiled-mulmat-prefetch.log), [`test-tiled-mulmat-recheck-baseline-partial.log`](./benchmarks/test-tiled-mulmat-recheck-baseline-partial.log) |
| 2026-12-22 | `63cce872` | Même forme synthétique Q4_K, variante AVX2 à quatre accumulateurs | 6 comparaisons baseline/candidate équilibrées, affinité CPU 0-7, minimum de 5 timings par exécution | Médiane repack: 0,0715 TF/s baseline contre 0,0725 TF/s candidate; étendues respectives 0,062-0,077 et 0,059-0,076 TF/s. Erreurs identiques. | Gain médian d'environ 1,4 %, inférieur à la variabilité observée et sans avantage reproductible; variante à quatre accumulateurs retirée, variante antérieure conservée. Ce microbenchmark ne mesure pas le serveur. Journal brut: [`test-tiled-mulmat-q4k-4acc-ab.log`](./benchmarks/test-tiled-mulmat-q4k-4acc-ab.log) |

Les autres mesures initiales et journaux de démarrage sont conservés dans [`benchmarks/`](./benchmarks/). Le protocole et les options exactes sont décrits dans [`benchmarks/README.md`](./benchmarks/README.md).

Ne pas ajouter un résultat sans préciser s'il s'agit d'une mesure serveur ou CLI, du décodage standard ou MTP, et si le modèle était déjà chargé/résident.

## Mesures et constats du 2026-12-24 (LXC, lecture seule)

### 1. Métadonnées réelles du GGUF local et recalcul de `M_step`

L'inspection en lecture seule de `/opt/models/GLM-5.3-Flash-CYBER-Q4_K_M-MTP.gguf` via `gguf-py` donne :

- taille totale des tenseurs : **195,50 Go** (182,08 GiB), **46 couches** (45 actives + `blk.45` / `nextn` MTP : **4,53 Go**);
- experts : 288 experts routés, 8 actifs par token (`expert_used_count = 8`), 1 expert partagé (`expert_shared_count = 1`);
- répartition par rôle (hors MTP) :
  - `routed_experts` : 183,91 Go (soit **5,11 Go** lus/token à 8/288);
  - `attn_and_indexer` : 3,14 Go;
  - `output_head` : 1,81 Go;
  - `shared_experts` : 0,73 Go;
  - `other_dense` : 0,70 Go;
  - `token_embd` : 0,67 Go (une seule ligne lue par token);
- **`M_step` réel estimé (sans MTP) : 11,49 Go / token (10,70 GiB)**, supérieur à l'estimation théorique initiale (~10,3 Go en supposant `0,55 o/param`);
- répartition par type de quantification (total) : `Q4_K` = **117,04 Go**, **`Q5_K` = 75,33 Go (38,5 %)**, `Q6_K` = 1,58 Go, `Q8_0` = 1,16 Go, `F32` = 0,39 Go.

En recoupant avec [`server-perf-window-2-host-output.log`](./benchmarks/server-perf-window-2-host-output.log) :

- au repos (`t = 150–180 s`), l'IMC hôte lit ~0,30–0,36 GiB/s et écrit ~0,08 GiB/s;
- en génération stable (`t = 40–120 s`), l'IMC lit **35 582 MiB/s (37,31 Go/s)** et écrit **1 275 MiB/s (1,34 Go/s)** — la quasi-totalité du trafic DRAM provient donc bien de `llama-server`;
- à 2,935 tok/s (0,3407 s/token), cela correspond à **12,71 Go lus/token** (~1,10× `M_step` théorique) et **0,46 Go écrits/token**.

### 2. Bande passante mémoire soutenue mesurée (benchmark C/OpenMP type STREAM dans le LXC)

Compilé hors dépôt avec `gcc -O3 -march=native -fopenmp` (tableaux `double` de 512 MiB par socket ou 1024 MiB bi-socket, alignés 4096 o, initialisation `first-touch`, meilleur temps après chauffe). Ces mesures remplacent l'estimation non vérifiée de 75 Go/s :

| Scénario | Threads | READ | COPY | TRIAD |
| --- | --- | --- | --- | --- |
| Node 0 local (`0-7`, RAM 0) | 8 | 38,58 Go/s | 32,42 Go/s | 36,04 Go/s |
| Node 1 local (`8-15`, RAM 1) | 8 | 37,55 Go/s | 32,49 Go/s | 35,50 Go/s |
| Cross-socket (`0-7`, RAM 1) | 8 | 24,65 Go/s | 24,42 Go/s | 24,69 Go/s |
| Bi-socket local `first-touch` (`0-15`) | 16 | **82,61 – 83,42 Go/s** | 63,96 – 64,20 Go/s | 70,60 – 70,77 Go/s |
| Bi-socket `--interleave=all` (`0-15`) | 16 | 71,80 – 72,56 Go/s | 51,56 – 51,63 Go/s | 56,46 – 56,75 Go/s |
| Bi-socket défaut sans pinning | 16 | 82,01 Go/s | 64,73 Go/s | 71,32 Go/s |
| Bi-socket local `first-touch` (`0-31`, SMT) | 32 | 81,21 Go/s | 62,11 Go/s | 70,16 Go/s |

Montée en charge par nombre de threads :

- Node 0 local (512 MiB, `0-7`) : 1T = 6,28 / 10,90 ; 2T = 12,11 / 20,70 ; 4T = 21,83 / 33,48 ; 6T = 31,87 / 35,63 ; 8T = 38,39 / 35,58 Go/s (`READ` / `TRIAD`).
- Bi-socket `0-15` (1024 MiB) : 2T = 11,06 / 20,25 ; 4T = 21,93 / 33,71 ; 8T = 38,52 / 35,72 ; 12T = 36,24 / 53,21 ; 16T = **83,42 / 70,60 Go/s** (`READ` / `TRIAD`).

**Interprétation factuelle :**

- Le plafond mémoire réel mesuré est **~83 Go/s en lecture** (~71 Go/s en TRIAD), bien en dessous du pic théorique Intel de 118 Go/s.
- Actuellement, `llama-server` (~37,3 Go/s lus) n'exploite que **~45 % de la bande passante READ réellement mesurée** (soit un facteur **~2,2×** de marge pure sur ce seul critère).
- Le SMT (32 threads) n'apporte **aucune bande passante DRAM supplémentaire** (81,2 contre 82,6–83,4 Go/s).
- `--interleave=all` pénalise déjà la bande passante de **−13 % en READ** et **−20 % en COPY/TRIAD**; un accès purement distant chute à **24,7 Go/s**.
- Avec `M_step = 11,49 Go/token`, le débit maximal théorique **sans MTP** borné par le READ mesuré (83 Go/s) est **~7,2 tok/s** (et **~6,2 tok/s** au niveau TRIAD / interleave). Dépasser 10 tok/s sur ce GGUF impose donc à la fois de récupérer la bande passante effective perdue et de rendre MTP rentable (ou de réduire `M_step`).

### 3. Pistes causales identifiées dans l'environnement et le code

1. **AutoNUMA actif (`numa_balancing = 1`) et fautes de pages massives** :
   - `/proc/sys/kernel/numa_balancing` vaut `1`; `/proc/vmstat` cumule `numa_pte_updates = 977 413 657`, `numa_hint_faults = 177 075 679` (dont `92 786 701` locaux, soit **~47,6 % distants**) et `numa_pages_migrated = 41 007 277`.
   - Dans [`server-perf-window-2-host-output.log`](./benchmarks/server-perf-window-2-host-output.log), `perf stat` rapporte `~1,71 million` de `minor-faults` par fenêtre de 5 s (soit ~342 000 fautes/s en temps réel, car le taux `~21 K/sec` affiché divise par `task-clock` cumulé sur 16 threads). À 4 KiB/page, cela équivaut à ~1,33 GiB/s — très proche du `cas_count_write` mesuré (1,28 GiB/s). À confirmer directement via `perf record` / delta `vmstat` pendant une génération.
   - `libggml-cpu.so` et `llama-server` ne sont pas liés à `libnuma`; en mode NUMA par défaut, aucune affinité CPU n'est imposée.
   - `transparent_hugepage/enabled` est sur `[madvise]`, `HugePages_Total = 0`.
2. **Absence de noyau `repack` AVX2 pour `Q5_K` (75,33 Go du modèle)** :
   - Dans `ggml/src/ggml-cpu/repack.cpp` (`ggml_repack_get_optimal_repack_type`), **AVX2** n'est activé que pour `Q4_0`, `Q4_K`, `IQ4_NL` et `MXFP4`.
   - `Q5_K` (**38,5 % de GLM-5.3-Flash-CYBER**), `Q6_K`, `Q8_0` et `Q2_K` n'ont **aucun `repack` AVX2** (NEON / AVX-512 / RVV uniquement) et retombent sur le chemin standard.
3. **Chargement NUMA cassé dans `llama-mmap.cpp`** :
   - Quand `--numa` est activé, `src/llama-mmap.cpp` force `prefetch = 0` et `posix_madvise(addr, file->size(), POSIX_MADV_RANDOM)` sur tout le fichier, ce qui désactive le readahead séquentiel sur les 182 GiB du GGUF et explique le blocage I/O observé lors des essais `--numa distribute`.
   - `ggml/src/ggml-cpu/ggml-cpu.c` épingle ensuite `thread_n % n_nodes` sans aligner la partition mémoire des tenseurs repackés sur les nœuds NUMA.

### 4. Mesures complémentaires à faire depuis l'hôte Proxmox (`192.168.0.178`, lecture seule)

- `dmidecode -t memory` (vitesse effective MT/s et nombre de DIMM/canaux réellement peuplés par socket).
- `numactl -H`, `lscpu | head -n 30` et état des fréquences / gouverneur CPU côté hôte.
- `perf record -F 49 -g -p <PID_HOTE> -o /tmp/llama-perf.data -- sleep 45` pendant une génération chaude de 96 tokens, suivi de `perf report --stdio --no-children | head -n 60`, pour trancher entre coût `Q5_K` non repacké, `Q4_K` repacké, fautes noyau (`numa_balancing` / `migrate_pages`) et synchronisation.
- Compteurs mémoire locaux/distants si exposés par le noyau PVE (`mem_load_uops_l3_miss_retired.local_dram` / `.remote_dram`).

## Implémentation du fork `xeonllama.cpp` et mesures end-to-end (2026-12-24)

Toutes les modifications sont **génériques** (aucun code ni script spécifique à GLM-5.3-Flash) et s'appliquent automatiquement à tout modèle GGUF pris en charge par llama.cpp sur CPU AVX2 / bi-socket NUMA (y compris le futur DeepSeek V4.1 Flash 1214).

### Modifications implémentées

1. **Kernels AVX2 `Q5_K` et `Q6_K` (`gemv` et `gemm`)** dans `ggml/src/ggml-cpu/arch/x86/repack.cpp`, `ggml/src/ggml-cpu/arch-fallback.h` et activation dans `ggml/src/ggml-cpu/repack.cpp` :
   - Déblocage de `CPU_REPACK` (`q5_K_8x8_q8_K`, `q6_K_8x8_q8_K`) sur x86 AVX2 (couvre les 75,33 Go de `Q5_K` et 1,58 Go de `Q6_K` de GLM, ainsi que tous les modèles `Q4_K_M`/`Q5_K`/`UD-Q4_K_XL`).
   - Accumulation `int16_t` scindée / promotion `int32_t` mathématiquement exempte de débordement (`max <= 32 256 < 32 767`).
   - Boucle `Q5_K` `gemv` restructurée par paire de blocs pour éviter les débordements de registres sur Haswell/Broadwell (16 registres YMM).
   - Correction `if (src0_cur_start >= src0_cur_end) continue;` dans `forward_mul_mat_id` (était `return;`).
   - Conseil `MADV_HUGEPAGE` sur l'intérieur aligné 2 MiB des gros buffers `CPU_REPACK`.
2. **Correction du chargement NUMA dans `src/llama-mmap.cpp`** :
   - Suppression du `POSIX_MADV_RANDOM` forcé sur tout le fichier quand `--numa` est activé (`prefetch = 0` conservé pour éviter `MAP_POPULATE` avant le placement NUMA; `POSIX_MADV_RANDOM` conservé uniquement sur les `lazy_ranges` explicites).
   - Résout le blocage I/O observé auparavant avec `--numa distribute` (qui charge désormais les 182 GiB sans blocage).
3. **Épinglage NUMA par blocs contigus et cœurs physiques 1:1** dans `ggml/src/ggml-cpu/ggml-cpu.c` :
   - `GGML_NUMA_STRATEGY_DISTRIBUTE` assigne `node_num = (thread_n * n_nodes) / n_threads` (threads `0..7` → nœud 0, `8..15` → nœud 1) au lieu de `thread_n % n_nodes`.
   - Détection des paires SMT via `/sys/devices/system/cpu/cpu%u/topology/thread_siblings_list` et épinglage 1:1 sur des cœurs physiques distincts quand `threads_per_node <= phys_cores_per_node`.
4. **Repack parallèle et shardé NUMA ligne par ligne (`MPOL_BIND`)** dans `ggml/src/ggml-cpu/repack.cpp` :
   - Helper générique `xeon_repack_8_bl_parallel_numa` utilisé par `Q4_K`, `Q5_K` et `Q6_K`.
   - Quand `ggml_is_numa()` est actif, chaque tranche 2D ou expert MoE (`ne[2]`) voit ses bandes de lignes contiguës attachées via le syscall Linux `SYS_mbind` (`MPOL_BIND`, sans dépendance `libnuma`) au nœud NUMA correspondant exactement au découpage de `forward_mul_mat` / `forward_mul_mat_id`.
   - Repack exécuté en parallèle via OpenMP (`#pragma omp parallel for schedule(static)`, plafonné à 16 threads).
5. **Banc d'essai K-quants** dans `tests/test-tiled-mulmat.cpp` (`--bench-kquants`) : correction + performance `Q4_K`/`Q5_K`/`Q6_K` dense et `MUL_MAT_ID`.

### Résultats microbenchmark (`test-tiled-mulmat --bench-kquants`, 8 threads)

Tous les tests de correction numériques passent (`PASS`) : `Q5_K` repack `max_err = 3,05e-05` (`mmid 1024x1024x8`), `Q6_K` repack `max_err = 4,58e-05`.

| Forme | Type | `std` TF/s | `repack` TF/s | Gain `repack/std` |
| --- | --- | --- | --- | --- |
| `dense 4096x4096 * 4096x64` | `Q5_K` | 0,055 | 0,100 | **1,81×** |
| `dense 4096x4096 * 4096x64` | `Q6_K` | 0,068 | 0,102 | **1,49×** |
| `dense 4096x4096 * 4096x8` | `Q5_K` | 0,016 | 0,020 | **1,29×** |
| `dense 4096x4096 * 4096x8` | `Q6_K` | 0,016 | 0,020 | **1,26×** |
| `mmid 1024x1024x8 cne1=1` | `Q5_K` | 0,033–0,034 | 0,054–0,055 | **1,60–1,66×** |
| `mmid 1024x1024x8 cne1=1` | `Q6_K` | 0,038–0,041 | 0,046–0,051 | **1,11–1,34×** |
| `mmid 2048x2048x8 cne1=1` | `Q5_K` | 0,029–0,037 | 0,054–0,068 | **1,45–2,28×** |
| `mmid 2048x2048x8 cne1=1` | `Q6_K` | 0,033–0,035 | 0,042–0,045 | **1,19–1,36×** |

### Résultats end-to-end `llama-server` (`GLM-5.3-Flash-CYBER-Q4_K_M-MTP.gguf`, `--parallel 1`, ctx 2048, 16 threads)

| Version | Chargement | Warmup PP (16 tok) | Warmup TG (16 tok) | Hot-1 TG | Hot-2 / Hot-3 TG | `numastat` N0 / N1 | `numa_hint_faults` (local %) |
| --- | --- | --- | --- | --- | --- | --- | --- |
| Amont `63cce872` (baseline défaut) | 11m40s | 0,46 tok/s (35,1s) | 0,75 tok/s | 1,20 tok/s | 3,41 – 3,43 tok/s | — | — |
| Amont post-reboot (`7.0.14-36-pve`) | ~9m | 0,45 tok/s (35,6s) | 0,71 tok/s | 1,25 tok/s | 2,98 – 3,02 tok/s | ~111 / 117 Go | — |
| Amont `perf` (2026-12-23) | — | — | — | — | 2,93 – 2,94 tok/s | — | ~342k minor/s |
| Amont `--numa distribute` | Bloqué I/O (>8–10m) | — | — | — | — | 23,8 / 0,37 Go | — |
| **Fork v1** (AVX2 `Q5_K`/`Q6_K` + `mmap` + affinité contiguë) | 12m40s | 5,03 tok/s (3,2s) | 3,13 tok/s | 3,21 tok/s | 3,21 – 3,23 tok/s | 116,2 / 81,7 Go | 4 120 809 (**49,9 %**) |
| **Fork v2** (+ repack parallèle `MPOL_BIND` + cœurs phys. 1:1) | **7m58s** | **6,62 tok/s (2,4s)** | **4,16 tok/s** | **4,20 tok/s** | **4,34 – 4,36 tok/s** | **115,9 / 112,0 Go** | **1 449 052 (69,8 %)** |

Mesures brutes enregistrées : [`server-xeon-numa-t16-results.json`](./benchmarks/server-xeon-numa-t16-results.json) et [`server-xeon-v2-numa-t16-results.json`](./benchmarks/server-xeon-v2-numa-t16-results.json).

**Analyse factuelle des gains :**
- **+27 % vs la meilleure baseline amont chaude (`3,42` → `4,36 tok/s`)**, **+48 % vs la série profilée `perf` (`2,93` → `4,36 tok/s`)**.
- **Warmup PP ×14,4** (`0,46` → `6,62 tok/s`), **Warmup TG ×5,5** (`0,75` → `4,16 tok/s`), **Hot-1 TG ×3,5** (`1,20` → `4,20 tok/s`), et **débit stable dès le premier token**.
- **Chargement réduit de 37 %** (`12m40s` → `7m58s`, et **−32 %** vs amont `11m40s`) tout en repackant 77 Go supplémentaires (`Q5_K`/`Q6_K`).
- **`numa_hint_faults` réduits de 65 %** (`4,12M` → `1,45M`) et localité passée de **49,9 % à 69,8 %**, `numastat` équilibré à **50,8 % / 49,2 %**.
- Bande passante utile implicite à `4,36 tok/s` (`11,49 Go/token`) : **~50,1 Go/s de poids utiles** (~55 Go/s DRAM lus avec surcoût ~1,10×), contre 37,3 Go/s mesurés auparavant — soit un passage de **45 % à ~66 %** de la bande passante READ STREAM mesurée (83 Go/s).

### Pistes restantes pour pousser plus loin (vers 6–7 tok/s bruts et 10+ tok/s avec MTP)
1. **Éliminer les ~30 % de `numa_hint_faults` restants** (`438k` sur 75 s) : étendre `MPOL_BIND` / NUMA-awareness aux tenseurs non repackés (`Q8_0`, `F32`, `attn`/`indexer`, `output.weight` si non aligné), et mesurer l'impact de `numa_balancing=0` sur l'hôte Proxmox.
2. **Re-mesurer MTP (`--spec-type draft-mtp`)** maintenant que le décodage et le batch `gemm` `Q5_K`/`Q6_K` sont nettement plus rapides (`mean len` mesuré auparavant à 2,11).
3. **Kernels AVX2 `repack` pour `Q2_K` / `Q8_0` / `IQ*`** (utiles pour les quants type `UD-Q4_K_XL` du futur DeepSeek V4.1 Flash 1214).
4. **Optimisation du chemin `forward_mul_mat_id` / synchronisation** entre les 2 sockets (capturer un `perf record` sur le build v2 pour cibler les derniers cycles perdus entre ~55 et ~71–83 Go/s).

## Fork v3 : `MPOL_BIND` universel sans repack + `Q5_K` chain-free + analyse MTP MoE (2026-12-25)

### Découverte clé (mesure 16 cœurs réels sur `K=4096 R=2048 E=128`)

Un microbenchmark direct des noyaux `REPACK` contre `STD ggml_vec_dot` avec placement `MPOL_BIND` 50/50 et épinglage 1:1 sur cœurs physiques a montré que **sur Xeon E5 AVX2 (sans AVX-512 / AVX-VNNI), `STD vec_dot` + `MPOL_BIND` bat `CPU_REPACK` en décodage mono-token sur les trois formats** :

| Type | `REPACK` AVX2 | `STD vec_dot` + `MPOL_BIND` | `STD` après `Q5_K` chain-free | `raw_read` local DRAM |
| --- | --- | --- | --- | --- |
| `Q4_K` | 46,78 Go/s | **57,74 Go/s** (+23 %) | 48,33 – 57,74 Go/s | 71,9 – 74,1 Go/s |
| `Q5_K` | 38,28 Go/s | 45,68 Go/s (+19 %) | **51,44 Go/s (+34 %)** | 76,2 – 76,9 Go/s |
| `Q6_K` | 30,58 Go/s | 66,55 Go/s (×2,18) | **67,16 Go/s (×2,20)** | 77,7 – 79,5 Go/s |

La répartition exacte du GGUF local (`GLM-5.3-Flash-CYBER-Q4_K_M-MTP.gguf`, hors MTP) montre que `Q5_K` + `Q6_K` couvrent **6,24 Go sur 11,49 Go lus/token (54,3 %)** (`ffn_down_exps` 100 % `Q5_K`, `shared_exp` 100 % `Q5_K`, `output.weight` 100 % `Q5_K`/`Q6_K`, `attn` 88 % `Q5_K`/`Q6_K`).

### Implémentation v3

1. **`ggml/src/ggml-cpu/arch/x86/quants.c` (`ggml_vec_dot_q5_K_q8_K`)** :
   - Vectorisation de `acc_m` (`__m128`, suppression du `hsum` + `_mm_extract_epi32` scalaire dans la boucle).
   - Extraction des bits forts `qh` sans chaîne de dépendance (`hb_pairs[4]` avec décalages constants indépendants).
2. **`src/llama.cpp`, `src/llama-impl.h` et `src/llama-model-loader.cpp`** :
   - Ajout de `llama_xeon_numa_distribute()` et de `xeon_mbind_tensor_rows()` exécuté juste avant `file->read_raw()` en mode `--load-mode none` + `--numa distribute`.
   - Fonctionne de façon **100 % générique** pour tous les modèles et tous les formats de quantification (`Q2_K` à `F32`), sans aucune conversion CPU de repack.
3. **Lanceur serveur** : [`scripts/xeon-e5/start-server.sh`](../../scripts/xeon-e5/start-server.sh) (mode `fast` par défaut, support `--mode repack`, `--mtp`, `--draft-max`).

### Résultats serveur v3 (`GLM-5.3-Flash-CYBER-Q4_K_M-MTP.gguf`, `--parallel 1`, ctx 2048, 16 threads, `--poll 100`)

| Essai | Chargement | `numastat` N0 / N1 | Localité NUMA (`hint_faults`) | Warmup PP | Warmup TG | Hot TG |
| --- | --- | --- | --- | --- | --- | --- |
| **v3 `fast` (standard)** | **4m58s** | **91,1 / 91,4 Go (182,5 Go)** | **94,15 %** (`1,32M / 1,40M`) | 5,21 tok/s | **4,24 tok/s** | **4,38 / 4,47 / 4,46 tok/s** |
| v3 `fast` + `--mtp` (`draft_max=3`) | 5m09s | 93,2 / 93,9 Go (187,1 Go) | 74,4 % (`2,52M / 3,38M`) | 6,34 tok/s | 3,11 tok/s | 3,23 / 3,15 / 3,27 tok/s (`54/117`, `mean len 2,35`) |

Mesures brutes : [`server-xeon-v3-fast-mtp0-t16-results.json`](./benchmarks/server-xeon-v3-fast-mtp0-t16-results.json) et [`server-xeon-v3-fast-mtp1-t16-results.json`](./benchmarks/server-xeon-v3-fast-mtp1-t16-results.json).

**Pourquoi MTP `draft_max=3` ralentit sur un MoE à 288 experts :**
42 appels de vérification sur 96 tokens avec 117 drafts (`~3,79` tokens vérifiés/appel) prennent **`691 ms/appel`** contre `223 ms` en `batch = 1`. Sur un MoE à 288 experts / 8 actifs, vérifier ~3,8 tokens active ~28 experts distincts (~17,9 Go d'experts + 6,4 Go dense + 0,9 Go draft ≈ **`25,2 Go/appel`**), soit `25,2 / 2,35 = 10,7 Go/token` à plus faible efficacité batch. Voir l'analyse complète et la feuille de route vers 10 tok/s dans [`roadmap-10tps.md`](./roadmap-10tps.md).
