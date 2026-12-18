# Runbook d'astreinte — OréadeTrack (cluster oreade-ha)

David.K — version J5 (18/12/2026), mise à jour après ORE-2041, ORE-2042 et ORE-2043 (ajouts marqués **[J5]**).

**Le lab en 30 secondes.** Trois VM Ubuntu : `adm` 192.168.56.10 (Zabbix, Ansible, compte `oreade`),
`n1` 192.168.56.11 et `n2` 192.168.56.12 (cluster Pacemaker/Corosync `oreade-ha`, deux nœuds, STONITH
désactivé). Le service client est nginx derrière la **VIP 192.168.56.100** (`http://192.168.56.100/health`).
nginx est démarré **par Pacemaker** (ressource `oreade_web`, groupe avec la VIP), jamais par systemd.
Zabbix : `http://192.168.56.10:8080`, tableau de bord « Oreade - Exploitation ». Journal des alertes :
`/var/log/zabbix/alerts.log` sur adm. Depuis adm : `su - oreade; cd oreade-infra` puis `ansible n1 -a '...'`.

**Ordre de bissection (toujours le même)** : client → ressource cluster → appartenance et quorum →
réseau → service local → système → conformité (Ansible / Git).

**[J5] Règles apprises** : `/health` à 200 ne prouve pas que le site sert ses pages (ORE-2041) ;
l'étape conformité commence par `ansible-playbook site.yml --check --diff` et on corrige **par le code**,
jamais en éditant un fichier sur le nœud (ORE-2043) ; ne rien redémarrer avant d'avoir la cause.

---

## Alerte : OreadeTrack : VIP indisponible — sévérité High (4)

**Ce que ça veut dire** : depuis adm, la page `http://192.168.56.100/health` n'a pas répondu « 200 » deux fois de suite (1 minute).
**Impact client probable** : service coupé.
**Premières vérifications** :
1. *Client* — `curl -s -m 3 -i http://192.168.56.100/health` depuis adm → attendu `HTTP/1.1 200` et un en-tête `X-Served-By: n1` ou `n2`.
   **[J5]** Tester aussi `/` : si `/health` = 200 mais `/` ≠ 200, passer à la fiche « page d'accueil en erreur ».
2. *Ressource cluster* — `ansible n1 -a 'pcs status'` → attendu : `oreade_vip` et `oreade_web` **Started** sur le même nœud, aucune ressource *Stopped/disabled*, aucune ligne *Failed Resource Actions*.
3. *Appartenance/quorum* — dans la même sortie : `Online: [ n1 n2 ]` ; sinon `ansible n1,n2 -a 'corosync-quorumtool -s'` → `Quorate: Yes`.
4. *Réseau* — `ansible n1,n2 -a 'ip -4 -br addr show enp0s8'` → la VIP 192.168.56.100 présente sur **un seul** nœud ; `ping -c2 192.168.56.100`.
5. *Service local* — sur le porteur : `ansible nX -a 'curl -s -m 3 http://127.0.0.1/health'` et `ansible nX -a 'nginx -t'`.
6. *Système* — `ansible n1,n2 -a 'df -h /'` et `-a 'uptime'` (disque plein, charge).
**Actions autorisées** sans escalade : `pcs resource enable oreade_web` si la ressource est désactivée ; `pcs resource cleanup oreade_web` après avoir lu l'erreur ; relancer `ansible-playbook site.yml` (remet la conf nginx conforme au dépôt).
**À ne surtout pas faire** : `systemctl start nginx` à la main (Pacemaker perd le contrôle, risque de deux nginx) ; `pcs cluster stop --all` ; modifier la conf directement sur un nœud sans passer par Git/Ansible.
**Escalade** : responsable exploitation au bout de **15 min** sans retour du service, immédiatement si `pcs status` montre des erreurs que vous ne comprenez pas.

---

## Alerte : OreadeTrack : cluster degrade (moins de 2 noeuds en ligne) — sévérité Average (3)

**Ce que ça veut dire** : au moins un nœud ne voit plus son partenaire dans le cluster ; le service tourne peut-être, mais sans secours.
**Impact client probable** : aucun pour l'instant (service sur un seul nœud) ; coupure à la prochaine panne.
**Premières vérifications** :
1. *Client* — `curl -s -m 3 http://192.168.56.100/health` → 200 attendu (sinon traiter d'abord « VIP indisponible »).
2. *Appartenance* — `ansible n1,n2 -a 'pcs status nodes'` → attendu `Online: n1 n2` ; noter **qui** est *Offline/standby*.
3. *Nœud absent joignable ?* — `ping -c2 192.168.56.12` (ou .11) et `ansible nX -m ping` ; si muet : VM arrêtée/gelée → console VirtualBox.
4. *Pile cluster locale* — `ansible nX -a 'systemctl is-active corosync pacemaker'` → `active` ×2 ; `-a 'pcs node attribute'` / `pcs status` pour un nœud en **standby**.
5. *Réseau du cluster* — `ansible nX -a 'corosync-cfgtool -s'` → lien *connected* vers l'autre nœud ; pare-feu (`ufw status`, **[J5]** `nft list ruleset` sur **chaque** nœud).
**Actions autorisées** sans escalade : `pcs node unstandby nX` si le nœud a été mis en standby ; `systemctl start corosync pacemaker` (ou `pcs cluster start`) sur le nœud arrêté ; démarrer la VM arrêtée.
**À ne surtout pas faire** : déplacer les ressources (`pcs resource move`) tant que le nœud absent n'est pas revenu ; redémarrer le nœud **porteur** du service ; vider la conf du nœud absent.
**Escalade** : au bout de **1 h** si le nœud ne revient pas, ou tout de suite si l'alerte « split-brain » apparaît en même temps.

---

## Alerte : OreadeTrack : split-brain suspecte — sévérité Disaster (5)

**Ce que ça veut dire** : soit la VIP est portée par les deux nœuds à la fois, soit chaque nœud se croit seul alors que les deux sont vivants : le cluster s'est coupé en deux et chaque moitié peut servir de son côté.
**Impact client probable** : données incohérentes (réponses alternées de n1 et n2, écritures perdues).
**Premières vérifications** :
1. *Client* — `for i in 1 2 3 4 5 6; do curl -s -m 2 -o /dev/null -D - http://192.168.56.100/health | grep X-Served-By; done` → attendu **toujours le même** nœud.
2. *Ressource* — `ansible n1,n2 -a 'ip -4 -br addr show enp0s8'` → VIP sur **un seul** nœud ; `ansible n1,n2 -a 'pcs status resources'` → chacun doit voir le **même** porteur.
3. *Appartenance/quorum* — `ansible n1,n2 -a 'corosync-quorumtool -s'` → `Total votes: 2` des deux côtés ; si chacun voit 1 vote : partition confirmée.
4. *Réseau* — `ansible n1 -a 'ping -c2 -W1 192.168.56.12'` et l'inverse ; `ansible cluster -b -a 'corosync-cfgtool -s'` (**[J5]** le plus parlant : l'autre nœud apparaît `disconnected`) ; `ansible cluster -b -a 'nft list ruleset'` et `ufw status` : **[J5] cause d'ORE-2042 = une table nft qui jetait l'UDP 5405-5412** ; carte réseau VirtualBox du nœud.
**Actions autorisées** sans escalade : **prévenir avant d'agir** ; puis, une fois la cause réseau corrigée, laisser Corosync se reformer et vérifier `pcs status` des deux côtés. **[J5]** Retirer la cause suffit : Pacemaker voit le groupe actif deux fois et le ramène lui-même sur un nœud (≈ 30 s), puis `pcs resource cleanup oreade_web`. Vérifier `ip addr` sur **les deux** nœuds et `arping` (une seule MAC). Si la VIP reste doublée : `pcs cluster stop` **sur le nœud qui ne doit pas servir** (celui qui n'a pas les données de référence), puis `pcs cluster start` une fois le lien rétabli.
**À ne surtout pas faire** : redémarrer les deux nœuds en même temps ; `pcs cluster stop --all` ; `pcs resource cleanup` en boucle ; activer STONITH à chaud ; supprimer la VIP à la main sur un nœud sans arrêter Pacemaker de ce côté (il la remettra).
**Escalade** : **immédiate** (responsable exploitation + référent cluster), avant toute action destructive. Noter l'heure et les sorties des commandes 1 à 3 pour le post-mortem.

---

## Alerte : OreadeTrack : supervision aveugle sur <hôte> (aucune donnee depuis 3 min) — sévérité Average (3)

**Ce que ça veut dire** : Zabbix ne reçoit plus rien de cet hôte depuis 3 minutes : on ne sait plus ce qui s'y passe, et les autres alertes de cet hôte ne peuvent plus sonner.
**Impact client probable** : aucun en soi ; risque de ne pas voir une vraie panne.
**Premières vérifications** :
1. *Client* — `curl -s -m 3 http://192.168.56.100/health` → 200 (on vérifie d'abord le service, puisque la supervision ne le fait plus pour nous).
2. *Hôte joignable ?* — `ping -c2 <IP>` puis `ansible <hôte> -m ping` (pour adm : console de la VM). Si muet : VM arrêtée/gelée → traiter comme une panne de nœud (fiche « cluster dégradé »).
3. *Service local* — `ansible <hôte> -a 'systemctl is-active zabbix-agent2'` → `active` ; sinon `journalctl -u zabbix-agent2 -n 20`.
4. *Réseau de supervision* — depuis adm : `zabbix_get -s <IP> -k agent.ping` → `1` ; puis `zabbix_get -s <IP> -k cluster.nodes.online` → `2`. Si `agent.ping` répond mais pas la clé : problème de `UserParameter` (droits du groupe `haclient`, chemin `crm_mon`).
5. *Système* — `df -h /` (agent qui ne peut plus écrire son journal), `free -m`, horloge (`timedatectl`).
6. *Si les trois hôtes sont aveugles en même temps* — c'est adm : `systemctl status zabbix-server mariadb`.
**Actions autorisées** sans escalade : `ansible-playbook site.yml` (le rôle `monitoring` remet l'agent installé, configuré et démarré) ; `systemctl restart zabbix-agent2` sur l'hôte ; sur adm, `systemctl restart zabbix-server`.
**À ne surtout pas faire** : désactiver le déclencheur pour « faire taire » l'alerte ; toucher au cluster (pcs) pour un problème de sonde ; modifier `zabbix_agent2.conf` à la main (il serait écrasé au prochain passage Ansible : corriger le rôle dans Git).
**Escalade** : au bout de **1 h** si la sonde ne revient pas ; tout de suite si un nœud du cluster est injoignable.

---

## Alerte : OreadeTrack : page d'accueil en erreur (sonde /health toujours OK ?) — sévérité High (4) **[J5]**

**Ce que ça veut dire** : depuis adm, la page `/` du site (via la VIP) n'a pas répondu 200 deux fois de suite, alors que la sonde `/health` peut rester verte. Ajoutée après ORE-2041.
**Impact client probable** : site inutilisable (403, 404, 500, 503) bien que « tout soit vert ».
**Premières vérifications** :
1. *Client* — `curl -s -o /dev/null -w '%{http_code}\n' http://192.168.56.100/` et la même chose sur `/health` : si seul `/` échoue, le problème est **dans nginx ou ses fichiers**, pas dans le cluster. Faire 8 requêtes : un échec intermittent (ORE-2043) n'a pas la même cause qu'un échec permanent (ORE-2041).
2. *Ressource* — `pcs status resources` : un seul porteur, pas d'échec (élimine la bascule).
3. *Service local* — sur le porteur : `ansible nX -a "curl -s -o /dev/null -w '%{http_code}' http://127.0.0.1/"` puis `ansible nX -b -a 'tail -n 5 /var/log/nginx/error.log'` (*Permission denied*, *No such file*…).
4. *Système* — `ansible web -a 'ls -l /var/www/oreade/'` : propriétaire et droits de `index.html` (attendu `-rw-r--r-- root root`).
5. *Conformité* — `ansible-playbook site.yml --limit web --check --diff` : tout écart (droits, conf nginx modifiée à la main) apparaît ici.
**Actions autorisées** sans escalade : `ansible-playbook site.yml --limit web` (remet droits, page et configuration ; recharge nginx).
**À ne surtout pas faire** : `chmod`/éditer la conf à la main sur un nœud (la dérive reviendra ou divergera entre n1 et n2) ; redémarrer nginx ou la VM « pour voir » ; déplacer la ressource (la panne est sur les deux nœuds dans les deux cas rencontrés).
**Escalade** : au bout de **15 min** si `site.yml` ne rétablit pas le service, ou si le `--diff` montre un changement que vous ne comprenez pas.
