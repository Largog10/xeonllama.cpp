# Mesures brutes llama-server

Ces fichiers préservent les réponses API et journaux des essais réalisés le 2026-12-22. Ils sont conservés comme données propres à cette machine, à la demande de l'utilisateur; ils ne constituent pas une référence générale pour les Xeon E5.

## Environnement

- Commit source: `63cce872ae6c8e365c98fd04a39d48d7e88c8366`
- Machine visible: deux Xeon E5-2630 v3, 16 coeurs physiques, 32 CPU logiques, deux noeuds NUMA
- Build Release: `GGML_NATIVE=ON`, `GGML_OPENMP=ON`, `GGML_CPU_REPACK=ON`, `GGML_CUDA=OFF`
- Modèle local: `GLM-5.3-Flash-CYBER-Q4_K_M-MTP.gguf`, 195 512 877 856 octets
- Serveur lié à `127.0.0.1:18080`, `--parallel 1`, contexte 2048, Jinja activé
- Décodage standard, sans MTP

Le modèle et le build ne sont pas inclus dans le dépôt. Les chemins locaux apparaissant dans les journaux ne sont pas des chemins portables.

## Requête

Les mesures utilisent `/completion`, le même prompt, un seed fixe et une température nulle:

```json
{
  "prompt": "Explain in one short paragraph why memory bandwidth matters during CPU transformer token generation.",
  "n_predict": 96,
  "temperature": 0,
  "seed": 1
}
```

Le test initial à 16 threads contient un échauffement de 16 tokens, puis trois réponses de 96 tokens. Le fichier `server-baseline-threads16-hot-results.json` contient trois répétitions chaudes supplémentaires du même serveur. Le test à 32 threads utilise `--threads 32 --threads-batch 32`, un échauffement de 16 tokens et trois répétitions de 96 tokens. Les JSON conservent les timings retournés par l'API; les journaux associés conservent les messages de démarrage et les timings serveur.

## Fichiers

- `server-baseline-threads16-results.json`: première série à 16 threads, avec échauffement et répétitions.
- `server-baseline-threads16-hot-results.json`: trois répétitions chaudes à 16 threads.
- `server-baseline-threads16.log`: démarrage et timings du serveur de référence.
- `server-recheck-threads16-results.json`: vérification du baseline serveur à 16 threads; une chauffe puis trois réponses de 96 tokens, source `63cce872`.
- `server-post-reboot-threads16-results.json`: vérification après redémarrage sur le noyau PVE `7.0.14-36-pve`; la charge hôte était variable et le résultat n'est pas une comparaison contrôlée du noyau.
- `server-perf-window-2-results.json` et `server-perf-window-2-host-output.log`: trois réponses chaudes avec `perf stat` sur le processus serveur et les compteurs IMC hôte pendant 180 secondes; l'analyse des compteurs est dans le JSON, et la sortie brute communiquée depuis Proxmox est conservée dans le journal.
- `server-threads32-results.json`: échauffement et trois répétitions à 32 threads.
- `server-threads32.log`: démarrage et timings du serveur à 32 threads.
- `server-numa-distribute-threads16.log`: tentative NUMA interrompue avant que le serveur soit prêt.
- `server-mtp-threads16-*.json` et `server-mtp-threads16.log`: essais MTP à 16 threads, sans réglage du nombre de threads draft.
- `server-mtp-draft1-threads16-*.json` et `server-mtp-draft1-threads16.log`: essais MTP avec un thread draft.

Les journaux et JSON ont été vérifiés pour l'absence de chaînes ressemblant à des identifiants ou secrets. Avant d'ajouter de nouvelles mesures, vérifier aussi les URL, chemins et informations machine qui pourraient être sensibles.

## Comparaison des noyaux Q4_K

Les trois journaux `test-tiled-mulmat-*.log` comparent les chemins standard, repack et tiled sur des formes synthétiques, avec `/opt/xeonllama-build/bin/test-tiled-mulmat --bench`. Le cas `mmid 1024x1024x8`, `cne1=1`, `batch=1` sert de proxy pour un petit lot d'experts, pas de mesure de débit serveur. Chaque ligne affiche le minimum de cinq timings à 8 threads.

Pour exécuter uniquement ce cas Q4_K ciblé, utiliser `/opt/xeonllama-build/bin/test-tiled-mulmat --bench-mmid-q4k`; les tests de correction s'exécutent aussi avant la ligne de performance.

- `test-tiled-mulmat-release-baseline.log`: benchmark complet sans prélecture logicielle.
- `test-tiled-mulmat-prefetch.log`: benchmark de l'essai avec prélecture logicielle Q4_K AVX2, deux blocs en avance.
- `test-tiled-mulmat-recheck-baseline-partial.log`: reconstruction sans prélecture; le cas ciblé est complet, puis le journal s'arrête pendant la forme MMID suivante.
- `test-tiled-mulmat-q4k-4acc-ab.log`: six comparaisons alternées baseline/variante AVX2 à quatre accumulateurs, épinglées sur les CPU logiques 0-7.

La prélecture n'a pas montré de gain reproductible et a été retirée. Les différences de débit observées sur les trois chemins entre les exécutions indiquent une variabilité de mesure; ne pas en déduire une régression ou une accélération certaine. Aucun de ces journaux ne mesure `llama-server`.

L'essai MTP n'a pas battu le baseline standard et a été exécuté pendant une période de forte charge système; ses résultats ne sont pas comparables à la référence propre. L'essai à quatre accumulateurs n'a pas apporté de gain fiable et son code expérimental a été retiré.

La mesure `server-recheck-threads16-results.json` confirme que les deux dernières répétitions chaudes sont à environ 3,42 tokens/s, cohérentes avec la référence serveur antérieure de 3,421 tokens/s. La première réponse après la chauffe est beaucoup plus lente et ne doit pas être mélangée aux répétitions chaudes; cette vérification n'approche pas l'objectif de 10 tokens/s.

Le profil IMC du 2026-12-23 indique environ 38,65 GB/s de trafic DRAM total sur l'hôte pendant les intervalles actifs, pas le trafic propre au serveur. Le total représente environ 33 % du pic théorique Intel de 118 GB/s pour deux E5-2630 v3, et environ 52 % de l'estimation de 75 GB/s; il ne justifie donc pas la formulation « llama.cpp n'utilise qu'un quart de la bande passante ». Voir le calcul, les réserves et les pistes d'investigation dans [`../optimization-notes.md`](../optimization-notes.md#diagnostic-du-profil-cpu-et-mémoire).

Une seconde tentative `--numa distribute` a aussi été arrêtée avant que le serveur soit prêt: après 8 min 19 s, le processus attendait des I/O, avec environ 24,1 Go résidents et une répartition alors observée très majoritairement sur le nœud 0. Aucun résultat de génération n'en découle; ne pas en conclure que NUMA accélère ou ralentit le décodage.

La vérification post-redémarrage donne 2,984 et 3,025 tokens/s sur ses deux dernières répétitions, contre 3,405-3,430 dans l'ancienne référence. Elle n'est pas contrôlée: la charge hôte et la pression I/O ont varié pendant l'essai. `numastat -p` a montré un placement mémoire globalement équilibré sur les deux nœuds avec la politique NUMA par défaut. Cela ne mesure ni les accès distants pendant le décodage ni le débit DRAM; ne pas en déduire une cause. Voir les valeurs API dans `server-post-reboot-threads16-results.json`.
