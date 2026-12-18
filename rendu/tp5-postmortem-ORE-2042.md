# Post-mortem — ORE-2042 : split-brain du cluster oreade-ha

David.K — 18/12/2026 — statut : clos — format : 8 sections (sans recherche de coupable)

## 1. Résumé
Le 18/12 de 10:56 à 11:00, les deux nœuds du cluster OréadeTrack se sont crus seuls et ont **tous les deux
porté la VIP 192.168.56.100**. Cause déclenchante : une règle de pare-feu sur n2 qui bloquait le trafic
Corosync venant de n1 (incident injecté pour l'exercice). Cause racine : un cluster à deux nœuds **sans
fencing ni arbitre**, sur un seul lien Corosync, dont le pare-feu n'est pas géré comme du code. Détecté en
29 s par la supervision, résolu en 3 min 29 s sans redémarrer de VM.

## 2. Impact
* Durée : 10:56:46 → 11:00:44 (≈ 4 min).
* Pendant la panne, deux serveurs répondaient à la même IP : selon le cache ARP du client, les requêtes
  allaient à n1 ou à n2. Sur notre test, 6/6 vers n2 ; aucune erreur visible, mais **risque d'écritures
  divergentes** pour une application avec état (ici le site est statique : pas de perte de données).
* Aucune donnée perdue, aucune VM redémarrée.

## 3. Chronologie (heure locale ; chaque ligne a sa source)
| Heure | Événement | Source |
|---|---|---|
| 10:56:46 | Règle `nft … ip saddr 192.168.56.11 udp dport 5405-5412 drop` posée sur n2 | `tp5-preuves/i2.txt` |
| 10:57 (≈) | Corosync n2 : `Token has not been received in 3431 ms`, `A processor failed, forming new configuration`, membres = {2} | `journalctl -u corosync` sur n2, `tp5-preuves/e2.txt` |
| 10:57 (≈) | Chaque partition « with quorum » (`two_node`) ; n2 démarre `oreade_vip` + `oreade_nginx` | `crm_mon -1`, `tp5-preuves/d2.txt` |
| 10:57:13 | Alerte Zabbix PROBLEME *cluster dégradé* (Average) | `alerts.log` |
| 10:57:15 | Alerte Zabbix PROBLEME *split-brain suspecté* (Disaster) | `alerts.log` |
| 10:58–10:59 | Diagnostic : VIP sur n1 et n2 (`ip addr`), deux MAC (`arping`), liens `disconnected` (`corosync-cfgtool`) | `tp5-preuves/d2.txt` |
| 10:59 | Cause trouvée : table `inet panne` dans `nft list ruleset` sur n2 | `tp5-preuves/e2.txt` |
| ≈ 11:00 | Correction : `nft delete table inet panne` sur n2 | `tp5-preuves/c2.txt` |
| 11:00:44 | RESOLU *split-brain suspecté* (durée 3 min 29 s) | `alerts.log` |
| 11:00:46 | RESOLU *cluster dégradé* | `alerts.log` |
| 11:01 | Vérification : Online n1 n2, groupe Started n2 seul, VIP sur n2 seul, 200 | `tp5-preuves/v2.txt` |

## 4. Cause racine
* **Cause déclenchante** : une règle nftables sur n2 jetait les paquets UDP 5405-5412 venant de n1 :
  Corosync ne recevait plus le jeton, chaque nœud a formé une membership à lui seul.
* **Cause racine** : l'architecture accepte qu'une simple perte du lien Corosync produise deux nœuds actifs.

Cinq pourquoi :
1. *Pourquoi la VIP était-elle portée deux fois ?* Parce que chaque nœud a démarré le groupe `oreade_web`.
2. *Pourquoi chacun l'a-t-il démarré ?* Parce que chacun se croyait seul : Corosync ne voyait plus l'autre
   (le lien était coupé par la règle de pare-feu).
3. *Pourquoi « seul » suffisait-il pour démarrer ?* Parce que `two_node: 1` donne le quorum à un nœud isolé
   et que **STONITH est désactivé** : aucun nœud ne peut éteindre l'autre avant de prendre les ressources.
4. *Pourquoi pas de fencing ni d'arbitre ?* Parce que le cluster a été monté au TP2 avec
   `stonith-enabled=false` pour simplifier le lab, et ce choix n'a jamais été réévalué ; il n'y a ni
   *quorum device* (qnetd) ni second anneau Corosync.
5. *Pourquoi une règle de pare-feu a-t-elle pu couper Corosync sans être vue ?* Parce que le pare-feu
   des nœuds n'est **pas décrit dans Ansible** : aucun `--check` ne signale une règle ajoutée, et aucune
   revue n'encadre les changements réseau sur les nœuds du cluster.

Facteur aggravant observé : `Corosync main process was not scheduled for 3793 ms (threshold 2400 ms)` —
les VM manquent de CPU, ce qui rend le jeton Corosync fragile même sans panne.

## 5. Détection
Bonne : le déclencheur *split-brain suspecté* conçu jeudi a sonné 29 s après la cause, avec ses deux
conditions vraies (somme des VIP = 2 et chaque nœud ne voit qu'un nœud). Point faible : aucune alerte sur
la perte du lien Corosync lui-même, qui précède le split-brain.

## 6. Résolution
On a retiré la cause (la règle) **sans redémarrer** : Corosync a reformé le cluster à deux, Pacemaker a vu
le groupe actif sur deux nœuds et l'a ramené sur un seul (n2), puis `pcs resource cleanup` a effacé les
compteurs d'échec. Vérification par `ip addr` sur les deux nœuds, `arping` et 6 requêtes client.

## 7. Actions correctives
| # | Action | Type | Porteur | Échéance |
|---|---|---|---|---|
| 1 | Ajouter un **quorum device** (corosync-qnetd sur adm, `pcs quorum device add`) : un nœud isolé perd le quorum et arrête ses ressources | technique | David.K | bonus J5 / avant prod |
| 2 | Activer un **fencing** (agent `fence_vbox` en lab, IPMI/SBD en prod) et repasser `stonith-enabled=true` | technique | David.K | avant prod |
| 3 | Ajouter un **second lien Corosync** (knet link 1 sur une autre interface) pour qu'une seule panne réseau ne coupe pas le cluster | technique | David.K | sprint suivant |
| 4 | Décrire le **pare-feu des nœuds dans Ansible** (règle explicite d'autorisation Corosync 5405-5412 entre n1 et n2) : toute règle ajoutée à la main apparaît au `--check` | technique | David.K | sprint suivant |
| 5 | Superviser le **lien Corosync** (`corosync-cfgtool -s` → item « liens connectés ») pour alerter avant le split-brain | technique | David.K | sprint suivant |
| 6 | **Procédure de changement** : tout changement réseau/pare-feu sur un nœud du cluster passe par un ticket relu et une fenêtre de maintenance, jamais en direct | organisationnelle (non technique) | responsable d'exploitation | immédiat |
| 7 | **Exercice de split-brain** une fois par trimestre avec le runbook, chronométré | organisationnelle | équipe | trimestriel |

## 8. Ce qui a bien marché / leçons
* La supervision conçue jeudi a fait son travail : alerte Disaster en 29 s, avant toute plainte client.
* Le runbook a donné le bon ordre de bissection ; on n'a rien redémarré, ce qui a gardé les preuves
  (journaux, état ARP, règle nft) intactes.
* Leçon : en deux nœuds, la HA sans fencing ni arbitre est une illusion de sécurité ; le cluster
  « résiste » à l'arrêt d'un nœud mais pas à la perte du dialogue entre les deux.
