# TP4 / Projet J4 — Réponses (lot 3)

David.K — 17/12/2026 — lab Oréade (adm 192.168.56.10, n1 .11, n2 .12, VIP 192.168.56.100)

## 1. Les deux situations détectées par le déclencheur « split-brain suspecté »

Expression du déclencheur (sévérité *Disaster*) :

```
(last(/n1/cluster.vip.local)+last(/n2/cluster.vip.local))>1
or
(last(/n1/cluster.nodes.online)=1 and last(/n2/cluster.nodes.online)=1)
```

**Situation 1 — la VIP est portée par les deux nœuds en même temps.**
`cluster.vip.local` vaut 1 sur un nœud qui a l'adresse 192.168.56.100 sur `enp0s8`. En temps normal,
la somme n1 + n2 vaut exactement 1. Si elle vaut 2, les deux nœuds répondent à la même adresse IP :
les clients tombent sur l'un ou l'autre selon le cache ARP du routeur et les données divergent. C'est le
symptôme visible d'un split-brain déjà installé.

**Situation 2 — chaque nœud se croit seul, alors que les deux agents répondent.**
`cluster.nodes.online` compte les nœuds `online="true"` dans `crm_mon --output-as=xml`. Si n1 voit
1 nœud **et** n2 voit 1 nœud, c'est que les deux machines sont vivantes (sinon l'une des deux valeurs
n'arriverait pas à Zabbix) mais ne se voient plus : partition réseau du lien Corosync. Avec `two_node`
et STONITH désactivé, chaque moitié peut décider de démarrer les ressources : c'est le split-brain *en
train de se former*, avant même que la VIP soit dupliquée.

À distinguer du « cluster dégradé » : un seul nœud voit 1 nœud (l'autre est arrêté ou son agent ne
répond plus) → redondance perdue, mais pas de double porteur.

## 2. `enabled` de l'agent Zabbix et `enabled` de nginx : pourquoi la différence

| | zabbix-agent2 | nginx |
|---|---|---|
| Qui le démarre | **systemd**, au boot, sur **chaque** nœud | **Pacemaker** (ressource `oreade_web`), sur **un seul** nœud à la fois |
| État systemd voulu | `enabled` + `started` (rôle `monitoring`) | `disabled` (rôle `web` du TP3) |
| Pourquoi | la sonde doit tourner partout, y compris sur le nœud passif, pour dire « je suis vivant, je vois N nœuds, je n'ai pas la VIP » | si systemd démarrait nginx au boot, il tournerait sur les deux nœuds : Pacemaker ne maîtriserait plus où est le service et un retour de nœud pourrait créer deux serveurs actifs |

Règle : un service **géré par le cluster** est `disabled` dans systemd (le cluster est le seul chef
d'orchestre) ; un service **d'observation ou d'infrastructure locale** (agent de supervision, sshd,
corosync/pacemaker eux-mêmes) est `enabled`.

## 3. Test de bout en bout (§3.4)

`pcs resource disable oreade_web` puis `pcs resource enable oreade_web` : voir `tp4-alerts.log`
(PROBLEME « VIP indisponible » à 12:34:43, RESOLU à 12:37:10 ; second essai à 14:45 pour les captures
du tableau de bord `captures/15_dashboard_panne.jpg` et `captures/16_problems_panne.jpg`).

Le premier essai n'a **rien** écrit dans `alerts.log`. Deux défauts trouvés et corrigés :

* le type de média « Oreade - fichier alerts.log » avait été créé **désactivé** : les alertes existaient
  (`alert.get`) mais avec l'erreur *Media type disabled* → passé à `status = 0` ;
* quand la VIP ne répond pas, `curl --max-time 3` attend 3 s, soit exactement le délai d'attente par défaut
  de l'item (3 s) : l'item ne recevait **aucune valeur**, donc « VIP indisponible » (qui compare des valeurs)
  ne pouvait pas se déclencher, alors que « supervision aveugle sur adm » se déclenchait. Délai de l'item
  porté à 10 s : l'agent renvoie bien `000`. Leçon : une sonde doit toujours répondre plus vite que son
  propre délai d'attente.

## 4. Incident rencontré pendant le lot 2 (et corrigé)

Le premier `ansible-playbook site.yml` semblait bloqué. Diagnostic : chaque connexion SSH vers
`ansible@n1|n2` prenait 10 à 16 s, et `user@1002.service` (le gestionnaire systemd *utilisateur* du
compte `ansible`, qui lance aussi pipewire/wireplumber) était démarré puis tué à chaque session, au point
d'avoir consommé plusieurs minutes de CPU (`journalctl` : *user-1002.slice: Consumed 3min 48s CPU time*).
Correctif : `loginctl enable-linger ansible` sur n1 et n2 (le gestionnaire utilisateur reste actif, plus de
démarrage/arrêt à chaque connexion). Après correctif : `ansible cluster -m ping` répond.
