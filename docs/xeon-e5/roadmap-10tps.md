# Feuille de route vers 10 tokens/s sur Xeon E5 (DL360 Gen9)

Ce document synthétise les découvertes vérifiées du fork `xeonllama.cpp`, explique honnêtement la limite physique sur le matériel actuel (2× Xeon E5-2630 v3, 256 Go DDR4, ~83 Go/s STREAM READ mesuré) et liste les évolutions futures par ordre d'impact pour atteindre **10 tokens/s utiles** en génération (`TG`, `--parallel 1`).

---

## 1. Bilan des gains déjà obtenus (`GLM-5.3-Flash-CYBER-Q4_K_M-MTP.gguf`)

| Version | Chargement | RAM (`numastat` N0 / N1) | Localité NUMA | Warmup PP | Warmup TG | Hot TG (`96 tok`) |
| --- | --- | --- | --- | --- | --- | --- |
| Amont `63cce872` (baseline défaut) | 11m40s | ~111 / 117 Go (post-reboot) | ~50 % | 0,46 tok/s | 0,75 tok/s | 2,93 – 3,42 tok/s |
| Amont `--numa distribute` | Bloqué I/O (>8–10m) | 23,8 / 0,37 Go | — | — | — | — |
| Fork v1 (`Q5_K`/`Q6_K` repack + fix `mmap` + affinité contiguë) | 12m40s | 116,2 / 81,7 Go (198 Go) | 49,9 % | 5,03 tok/s | 3,13 tok/s | 3,21 – 3,23 tok/s |
| Fork v2 (+ repack parallèle `MPOL_BIND` + cœurs phys. 1:1) | 7m58s | 115,9 / 112,0 Go (228 Go) | 69,8 % | **6,62 tok/s** | 4,16 tok/s | 4,34 – 4,36 tok/s |
| **Fork v3 `fast`** (`--no-repack --load-mode none --numa distribute --poll 100` + `MPOL_BIND` universel + `Q5_K` chain-free) | **4m58s (×2,35)** | **91,1 / 91,4 Go (182,5 Go, −45,5 Go)** | **94,15 %** | 5,21 tok/s | **4,24 tok/s** | **4,46 – 4,47 tok/s (+31 % / +53 %)** |
| Fork v3 `fast` + MTP (`draft_max=3` défaut) | 5m09s | 93,2 / 93,9 Go (187 Go) | 74,4 % | 6,34 tok/s | 3,11 tok/s | 3,15 – 3,27 tok/s (`mean len 2,35`) |

> **Précision importante :** `6,62 tok/s` en v2 correspond au **prompt processing (`PP`) de chauffe** (16 tokens). Le débit de **génération (`TG`)** soutenu le plus rapide mesuré à ce jour est **`4,47 tok/s`** en mode `fast` standard (sans MTP).

---

## 2. Diagnostic physique : pourquoi le mur actuel est à ~4,5 tok/s

### Répartition exacte des octets lus par token (`M_step = 11,49 Go/token`)

L'analyse du GGUF local et le microbenchmark 16 cœurs (`MPOL_BIND` + cœurs physiques 1:1) montrent :

| Type | Octets / token | `REPACK` AVX2 | `STD vec_dot` + `MPOL_BIND` | `raw_read` local DRAM |
| --- | --- | --- | --- | --- |
| `Q4_K` | ~4,7 Go | 46,8 Go/s | **48,3 – 57,7 Go/s** | 71,9 – 74,1 Go/s |
| `Q5_K` (`ffn_down_exps`, `shared_exp`, `attn`, `output`) | ~5,6 Go | 38,3 Go/s | **51,4 Go/s (+34 %)** | 76,2 – 76,9 Go/s |
| `Q6_K` (`attn`, `output`) | ~1,2 Go | 30,6 Go/s | **67,2 Go/s (×2,20)** | 77,7 – 79,5 Go/s |

- **95 % du temps d'un token** (`~213 ms` sur `223,6 ms`) est consommé par `vec_dot` sur ces poids. Il ne reste que **~10 ms/token** pour attention, KV, routeur, RMSNorm, barrières OpenMP et HTTP.
- Le plafond absolu **sans MTP** sur ce GGUF (`11,49 Go/tok`) et ce serveur (`83,4 Go/s` STREAM READ mesuré) est :
  `83,4 / 11,49 = 7,26 tok/s`.
- **On est donc déjà à ~62 % du plafond physique STREAM READ** (et ~73 % du plafond TRIAD `70,6 Go/s`).

### Pourquoi MTP avec `draft_max = 3` ralentit sur un MoE très épars

Avec `draft_max = 3`, le serveur a vérifié **3,79 tokens/appel** (`117` drafts / `42` appels, `mean len = 2,35`). Sur un modèle à **288 experts / 8 actifs par token**, 3,8 tokens activent environ **~28 experts distincts** au lieu de 8 :

- `batch = 1` (sans MTP) : `6,4 Go` dense + `5,1 Go` experts = **`11,5 Go / step`** → `223 ms`.
- `batch = 4` (`draft_max = 3`) : `6,4 Go` dense + `~17,9 Go` experts + `~0,9 Go` drafts = **`~25,2 Go / step`** → `691 ms`.
- Coût net : `25,2 / 2,35 = 10,7 Go/token` — et la perte d'efficacité mémoire/calcul du lot fait chuter le débit à `3,27 tok/s`.

C'est une contrainte structurelle fondamentale des **MoE très épars sur CPU** : chaque token draft supplémentaire coûte très cher en lectures d'experts distincts.

---

## 3. Évolutions futures pour atteindre et dépasser 10 tokens/s

### A. Gains logiciels immédiats dans `xeonllama.cpp` (sans changer de matériel)

1. **Pousser `Q4_K` et `Q5_K` `vec_dot` AVX2 vers l'efficacité de `Q6_K` (86 %)**
   - Aujourd'hui : `Q6_K` = `67,2 Go/s` (86 %), `Q5_K` = `51,4 Go/s` (67 %), `Q4_K` = `48,3–57,7 Go/s` (66–78 %).
   - Cibles : déroulement **2 super-blocs en parallèle** (`acc0`/`acc1` indépendants pour masquer les 5 cycles de latence FMA Haswell), pré-calcul des masques de scales `Q4_K`/`Q5_K`, et test de lecture non-temporelle / unroll.
   - Gain visé : **`5,5 – 6,0 tok/s` sans MTP**.
2. **Tester et optimiser MTP à petit `draft_max` (`1` ou `2`)**
   - `draft_max = 1` (`batch = 2`) réduit fortement le nombre d'experts uniques lus (~15 vs ~28) tout en gardant le meilleur taux d'acceptation sur le 1er token draft.
   - À `5,5–6,0 tok/s` de base, un `draft_max = 1` rentable ouvre la zone **`7,0 – 8,5 tok/s`**.
3. **Cache LRU / réutilisation d'experts + filtrage MTP « expert-aware »**
   - Lors du draft spéculatif MoE, n'envoyer en vérification qu'un draft qui réutilise majoritairement des experts déjà actifs (ou borner le coût de vérification sur CPU).
   - Utile aussi pour **DeepSeek V4.1 Flash 1214** (avec sa table Engram sur SSD via `mmap`!).
4. **Désactiver `numa_balancing` (`0`) sur l'hôte Proxmox (avec accord explicite)**
   - Même avec `MPOL_BIND`, le noyau PVE exécute encore `2,3 M` de `numa_pte_updates` et `1,4 M` de `numa_hint_faults` par série (35–80k migrations sur les pages non liées comme KV/heap/buffers). Passer à `0` supprime ces fautes `PROT_NONE`.
5. **Mode hybride `vec_dot` + `gemm` et `HugePages` 2 MiB alignées**
   - Allouer les buffers poids sur frontières strictes de 2 MiB (`mmap(MAP_ANONYMOUS)` ou `posix_memalign(2 MiB)`) pour réduire les DTLB misses Haswell-EP (reach 4K = 4 Mo vs 2M = 2 Go).
   - Activer le chemin `tiled` / `gemm` AVX2 automatiquement pour le prompt processing (`PP`) et les vérifications batch (`>= 4`), tout en gardant `STD vec_dot` + `MPOL_BIND` pour le décodage `batch = 1`.
6. **Généralisation à DeepSeek V4.1 Flash 1214**
   - Notre mécanisme `MPOL_BIND` row-sharded dans `llama-model-loader.cpp` est **100 % générique** (tous modèles, tous quants).
   - Pour DeepSeek V4.1 avec Engram sur SSD (`lazy_ranges`), vérifier que `lazy_ranges` garde `POSIX_MADV_RANDOM` (déjà préservé dans `llama-mmap.cpp`!) tandis que le backbone MoE en RAM bénéficie du `MPOL_BIND` 50/50.
   - Ajouter des noyaux AVX2 optimisés pour `Q2_K` / `IQ4_XS` / `IQ2_XXS` si le quant cible (`UD-Q4_K_XL` / `UD-Q3_K_XL`) en utilise.

### B. Gains côté quantification (pour franchir **10+ tok/s** sur *ce* DL360 Gen9)

Avec `60–70 Go/s` effectifs sur les deux E5-2630 v3 actuels :
- `Q4_K_M` (`11,49 Go/tok`, dont `69,8 Go` de `ffn_down_exps` en `Q5_K`) → plafonne autour de **5,2–6,1 tok/s** sans MTP (~**7–8 tok/s** avec MTP optimisé).
- **`IQ4_XS` / `Q4_K_S` / quantification `Q4_K` sur `ffn_down_exps`** (~`8–9,5 Go/tok`) → **`6,5–8,0 tok/s`** sans MTP, **`9–12 tok/s`** avec MTP `draft_max=1–2`.
- **`UD-Q3_K_XL` / `IQ3`** (~`6,5–7,5 Go/tok`) → **`8–10 tok/s`** sans MTP, **`12–15 tok/s`** avec MTP.

### C. Gain matériel direct (option DL360 Gen9)

Sur le même châssis **DL360 Gen9**, les **Xeon E5-2630 v3** actuels limitent la DDR4 à **1866 MT/s** (plafond STREAM READ mesuré : **83 Go/s**). Un passage à une paire de **Xeon E5 v4** supportant **DDR4-2400** (ex. E5-2680 v4 / E5-2690 v4 / E5-2697 v4, sous réserve de compatibilité BIOS et barrettes DDR4-2400) augmente la bande passante DRAM réelle d'environ **+30 à +50 %** — ce qui propulse directement tout modèle au-dessus de **6–8 tok/s** bruts et **10–14 tok/s** avec MTP.

---

## 4. Utilisation du script serveur

Le lanceur prêt à l'emploi est disponible dans [scripts/xeon-e5/start-server.sh](../../scripts/xeon-e5/start-server.sh) :

```bash
# Mode recommande (fast: --no-repack --load-mode none --numa distribute --poll 100)
/opt/xeonllama.cpp/scripts/xeon-e5/start-server.sh

# Avec un autre modele et un autre contexte
/opt/xeonllama.cpp/scripts/xeon-e5/start-server.sh \
  --model /opt/models/mon-modele.gguf --ctx 4096 --port 8080

# Mode MTP (recommande de tester --draft-max 1 puis 2 sur les MoE)
/opt/xeonllama.cpp/scripts/xeon-e5/start-server.sh --mtp --draft-max 1

# Comparaison avec le mode repack AVX2 (Q4_K/Q5_K/Q6_K)
/opt/xeonllama.cpp/scripts/xeon-e5/start-server.sh --mode repack
```
