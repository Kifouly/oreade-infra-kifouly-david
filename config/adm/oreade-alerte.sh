#!/bin/sh
# Media type Zabbix "Oreade - fichier alerts.log" : $1 = destinataire, $2 = sujet, $3 = message
printf '%s | %s | %s | %s\n' "$(date '+%F %T')" "$1" "$2" "$3" >> /var/log/zabbix/alerts.log
