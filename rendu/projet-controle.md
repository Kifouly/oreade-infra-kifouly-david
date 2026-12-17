# Projet J4 — Lot 4.1 : un contrôle conçu

David.K — 17/12/2026

## 1. La question d'exploitation

> « Saurez-vous si la sonde elle-même s'arrête ? »

Les trois déclencheurs du lot 3 comparent une **valeur** à un seuil. Si l'agent Zabbix d'un nœud
s'arrête (paquet mis à jour, service tué, nœud gelé, pare-feu, disque plein), il n'y a plus de valeur :
Zabbix garde la dernière, et aucun déclencheur ne change d'état. Le tableau de bord reste **vert alors
qu'on est aveugle**. Sur un service réparti c'est grave : le déclencheur « split-brain suspecté » a
justement besoin des valeurs **des deux nœuds en même temps** ; s'il manque n2, un split-brain passe
inaperçu. C'est l'équivalent supervision de « le silence n'est pas une bonne nouvelle ».

## 2. Item et déclencheur

Pas de nouvel item : on surveille la **fraîcheur** des items existants, un par hôte.

| Hôte | Item surveillé (clé, type, intervalle) | Déclencheur |
|---|---|---|
| adm | `oreade.vip.http` (agent, entier, 30 s) | `nodata(/adm/oreade.vip.http,3m)=1` |
| n1 | `cluster.nodes.online` (agent, entier, 30 s) | `nodata(/n1/cluster.nodes.online,3m)=1` |
| n2 | `cluster.nodes.online` (agent, entier, 30 s) | `nodata(/n2/cluster.nodes.online,3m)=1` |

Nom : `OreadeTrack : supervision aveugle sur <hôte> (aucune donnee depuis 3 min)` — sévérité **Average (3)**.

Justification de la sévérité : le service client n'est pas forcément touché (nginx peut tourner très bien
avec un agent arrêté), donc pas *High* ni *Disaster* ; mais on a perdu la capacité de voir les incidents
graves, donc plus qu'un *Warning* : il faut agir dans l'heure, pas le lendemain. Même niveau que
« cluster dégradé » : dans les deux cas on a perdu une **redondance** (de service ou d'observation).

Le nom contient « OreadeTrack » : l'action existante l'envoie donc dans `/var/log/zabbix/alerts.log`
sans configuration supplémentaire.

## 3. Preuve

Test : `systemctl stop zabbix-agent2` sur n2 (via Ansible), attente 4 min, puis redémarrage et
`ansible-playbook site.yml` (le rôle `monitoring` remet l'agent dans l'état voulu : `started`).
Extrait de `alerts.log` (PROBLEME à l'arrêt, RESOLU après redémarrage) :

    2026-12-17 12:34:43 | alerts.log | RESOLU : OreadeTrack : supervision aveugle sur adm (aucune donnee depuis 3 min) | hote=adm resolu=2026.12.17 12:34:43 duree=2m 59s
    2026-12-17 12:41:32 | alerts.log | PROBLEME Average : OreadeTrack : supervision aveugle sur n2 (aucune donnee depuis 3 min) | hote=n2 debut=2026.12.17 12:41:32 valeur=2
    2026-12-17 12:44:35 | alerts.log | RESOLU : OreadeTrack : supervision aveugle sur n2 (aucune donnee depuis 3 min) | hote=n2 resolu=2026.12.17 12:44:35 duree=3m 3s

Capture associée : `captures/` (Problems pendant l'arrêt de l'agent de n2).

## 4. Risque de faux positif et parade

* **Redémarrage normal d'un nœud ou de l'agent** (maintenance, mise à jour) : quelques dizaines de
  secondes sans donnée. Parade : fenêtre de **3 min**, soit 6 contrôles de 30 s manqués ; un redémarrage
  d'agent (≈ 5 s) ou un reboot de VM (≈ 1 à 2 min) ne déclenche pas. Pour une maintenance plus longue,
  on pose une **période de maintenance** Zabbix sur l'hôte.
* **Serveur Zabbix lui-même arrêté ou surchargé** : au redémarrage, tous les `nodata` pourraient se
  déclencher en même temps (Zabbix tient compte du démarrage du serveur pour `nodata`, mais on ne s'appuie
  pas dessus). La lecture reste simple : « les trois hôtes aveugles en même temps » = regarder adm d'abord
  (fiche du runbook, point 6).
* **Un nœud volontairement arrêté** (test du lot 3, panne de vendredi) : l'alerte est alors *vraie* (on ne
  voit plus ce nœud) et vient en complément de « cluster dégradé » ; la fiche du runbook dit quoi en faire.
* On surveille un item **par hôte** et non chaque item : une sonde `UserParameter` en erreur passe l'item en
  *non supporté* (visible dans Latest data) sans faire sonner trois alertes pour la même cause.
