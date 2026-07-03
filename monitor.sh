#!/bin/bash

# tempat file .env
source /home/raynal/project2/.env

# Set status awal server dianggap hidup (0 = UP, 1 = DOWN)
SERVER_STATUS_DOWN=0

LOGFILE="/home/raynal/project2/log.txt"

send_telegram() {
curl -s -X POST https://api.telegram.org/bot$BOT_TOKEN/sendMessage \
-d chat_id=$CHAT_ID \
--data-urlencode "text=$(echo -e "$1")"
}

query() {
curl -s "$PROM_URL/api/v1/query" \
--data-urlencode "query=$1" \
| jq -r '.data.result[0].value[1] // 0'
}

get_name() {
curl -s "$PROM_URL/api/v1/query" \
--data-urlencode "query=node_uname_info{instance=\"$TARGET\"}" \
| jq -r '.data.result[0].metric.nodename // "Unknown"'
}

while true
do
DATE=$(date "+%Y-%m-%d %H:%M:%S")

# FITUR SAFETY NET: Cek apakah Server Target bisa di-ping atau tidak
ping -c 1 -W 2 "$TARGET_IP" > /dev/null

if [ $? -ne 0 ]; then
    # Cek apakah sebelumnya sudah tercatat mati?
    if [ $SERVER_STATUS_DOWN -eq 0 ]; then
        # Jika baru pertama kali mati, tulis log sekali saja! (Anti-Spam Log)
        echo "[$DATE] WARNING : Server Target ($TARGET_IP) Tidak Terjangkau. Berhenti mengecek." >> "$LOGFILE"
        SERVER_STATUS_DOWN=1 # Tandai bahwa server sekarang berstatus DOWN
    fi
    sleep 10
    continue
else
    # Jika server ternyata hidup/kembali normal
    if [ $SERVER_STATUS_DOWN -eq 1 ]; then
        echo "[$DATE] INFO : Server Target ($TARGET_IP) telah kembali online." >> "$LOGFILE"
        SERVER_STATUS_DOWN=0 # Kembalikan status ke UP
    fi
fi


# AMBIL STATUS APACHE VIA SSH
APACHE_STATUS=$(ssh -o ConnectTimeout=2 -o StrictHostKeyChecking=no ${SSH_USER}@${TARGET_IP} "systemctl is-active apache2" 2>/dev/null)

# penjelasan: Bersihkan string dari karakter aneh/enter gaib
APACHE_STATUS=$(echo "$APACHE_STATUS" | tr -d '\r\n[:space:]')

# penjelasan: Ambil metrik dasar server jika jaringan aman
CPU=$(query "100 - (avg(irate(node_cpu_seconds_total{mode=\"idle\",instance=\"$TARGET\"}[1m])) * 100)")
RAM=$(query "(1 - (node_memory_MemAvailable_bytes{instance=\"$TARGET\"} / node_memory_MemTotal_bytes{instance=\"$TARGET\"})) * 100")
DISK=$(query "clamp_max(max(irate(node_disk_io_time_seconds_total{instance=\"$TARGET\"}[1m])) * 100, 100)")
NAME=$(get_name)

CPU=$(printf "%.0f" $CPU 2>/dev/null || echo 0)
RAM=$(printf "%.0f" $RAM 2>/dev/null || echo 0)
DISK=$(printf "%.0f" $DISK 2>/dev/null || echo 0)

# EKSEKUSI AUTO-HEALING
if [[ "$APACHE_STATUS" == "inactive" || "$APACHE_STATUS" == "failed" ]]; then

    echo "[$DATE] ERROR : Apache mati terkonfirmasi, mencoba restart..." >> "$LOGFILE"

    send_telegram "🚨 SERVER ALERT [$NAME]

Apache mati (Status: $APACHE_STATUS).
Mencoba restart...

Time: $DATE"

    ssh -o ConnectTimeout=2 -o StrictHostKeyChecking=no ${SSH_USER}@${TARGET_IP} "sudo systemctl restart apache2"

    sleep 5

    NEW_STATUS=$(ssh -o ConnectTimeout=2 -o StrictHostKeyChecking=no ${SSH_USER}@${TARGET_IP} "systemctl is-active apache2" 2>/dev/null)
    NEW_STATUS=$(echo "$NEW_STATUS" | tr -d '\r\n[:space:]')

    if [[ "$NEW_STATUS" == "active" ]]; then
        send_telegram "✅ SERVER RECOVERY [$NAME]
Apache berhasil direstart.
Time: $DATE"
        echo "[$DATE] INFO : Apache berhasil direstart" >> "$LOGFILE"
    else
        send_telegram "❌ SERVER ERROR [$NAME]
Apache gagal direstart.
Time: $DATE"
        echo "[$DATE] ERROR : Apache gagal direstart" >> "$LOGFILE"
    fi

elif [[ -z "$APACHE_STATUS" ]]; then
    echo "[$DATE] WARNING : Koneksi SSH terputus/RTO. Server target tidak terjangkau." >> "$LOGFILE"
fi


# ALERT RESOURCE LIMITS
ALERT_MSG=""

if (( CPU > 80 )); then
ALERT_MSG+="CPU Overload: $CPU%
"
echo "[$DATE] WARNING [$NAME] CPU tinggi ($CPU%)" >> $LOGFILE
fi

if (( RAM > 80 )); then
ALERT_MSG+="RAM Overload: $RAM%
"
echo "[$DATE] WARNING [$NAME] RAM tinggi ($RAM%)" >> $LOGFILE
fi

if (( DISK > 80 )); then
ALERT_MSG+="DISK Overload: $DISK%
"
echo "[$DATE] WARNING [$NAME] Disk tinggi ($DISK%)" >> $LOGFILE
fi

if [ ! -z "$ALERT_MSG" ]; then
send_telegram "ALERT SYSTEM - $NAME

$ALERT_MSG
Time: $DATE"
fi

sleep 10
done