#!/bin/bash

# Tempat .env
source /home/raynal/project2/.env

LOGFILE="/home/raynal/project2/log.txt"

send_message() {
curl -s -X POST "https://api.telegram.org/bot$BOT_TOKEN/sendMessage" \
-d chat_id=$CHAT_ID \
--data-urlencode "text=$(echo -e "$1")"
}

query() {
RESULT=$(curl -s -X POST "$PROM_URL/api/v1/query" \
--data-urlencode "query=$1")
echo "$RESULT" | jq -r '.data.result[0].value[1] // 0'
}

get_name() {
RESULT=$(curl -s -X POST "$PROM_URL/api/v1/query" \
--data-urlencode "query=node_uname_info{instance=\"$TARGET\"}")
echo "$RESULT" | jq -r '.data.result[0].metric.nodename // "Local-Server"'
}

get_metrics() {
CPU=$(query "100 - (avg(irate(node_cpu_seconds_total{mode=\"idle\",instance=\"$TARGET\"}[1m])) * 100)")
RAM=$(query "(1 - (node_memory_MemAvailable_bytes{instance=\"$TARGET\"} / node_memory_MemTotal_bytes{instance=\"$TARGET\"})) * 100")
DISK=$(query "clamp_max(max(irate(node_disk_io_time_seconds_total{instance=\"$TARGET\"}[1m])) * 100, 100)")
NAME=$(get_name)

CPU=$(printf "%.0f" $CPU 2>/dev/null || echo 0)
RAM=$(printf "%.0f" $RAM 2>/dev/null || echo 0)
DISK=$(printf "%.0f" $DISK 2>/dev/null || echo 0)
}

OFFSET=0
while true
do
# penjelasan: Jalur getUpdates dikembalikan murni ke Telegram API tanpa dialihkan
UPDATES=$(curl -s "https://api.telegram.org/bot$BOT_TOKEN/getUpdates?offset=$OFFSET")
COUNT=$(echo "$UPDATES" | jq '.result | length' 2>/dev/null || echo 0)

if [ "$COUNT" -gt 0 ]; then
for update in $(echo "$UPDATES" | jq -c '.result[]'); do

UPDATE_ID=$(echo $update | jq '.update_id')
TEXT=$(echo $update | jq -r '.message.text')
OFFSET=$((UPDATE_ID + 1))

get_metrics

case "$TEXT" in
"/start")
send_message "Monitoring Server Aktif

Command:
/status -> Cek Semua Status
/cpu -> Cek Penggunaan CPU
/ram -> Cek Penggunaan RAM
/network -> Cek Data Transfer (Bandwidth)
/log -> Lihat Log Sistem
/apache -> Cek Apache Server Target
/help -> Bantuan"
;;

"/status")
if [ "$CPU" == "0" ] && [ "$RAM" == "0" ]; then
    send_message "⚠️ Gagal mengambil status! Bot tidak terhubung ke Prometheus ($PROM_URL). Pastikan satu jaringan Wi-Fi."
else
    send_message "STATUS SERVER: $NAME

CPU : $CPU%
RAM : $RAM%
DISK: $DISK%"
fi
;;

"/cpu")
if [ "$CPU" == "0" ] && [ "$RAM" == "0" ]; then 
    send_message "⚠️ Gagal check CPU! Jaringan bermasalah."
else 
    send_message "CPU $NAME: $CPU%"
fi
;;

"/ram")
if [ "$CPU" == "0" ] && [ "$RAM" == "0" ]; then 
    send_message "⚠️ Gagal check RAM! Jaringan bermasalah."
else 
    send_message "RAM $NAME: $RAM%"
fi
;;

"/log")
LOG=$(tail -n 10 $LOGFILE 2>/dev/null || echo "File log kosong atau tidak ditemukan.")
send_message "LOG TERAKHIR:
$LOG"
;;

"/apache")
# Cek apakah port 22 target kebuka sebelum menembak (Pencegah loop/gantung)
timeout 2 bash -c "cat < /dev/null > /dev/tcp/${TARGET_IP}/22" 2>/dev/null
if [ $? -ne 0 ]; then
    RESPONSE="⚠️ Gagal mengecek Apache! Server target ($TARGET_IP) tidak dapat dijangkau lewat jaringan ini."
else
    APACHE_PROM=$(query "node_systemd_unit_state{instance=\"$TARGET\",name=\"apache2.service\",state=\"active\"}")
    if [ "$APACHE_PROM" == "1" ]; then
        RESPONSE="🟢 Apache Target Server ($TARGET_IP): Active (Running)"
    else
        RESPONSE="🔴 Apache Target Server ($TARGET_IP): Inactive (Mati/Down)"
    fi
fi
send_message "$RESPONSE"
;;

"/help")
send_message "BANTUAN COMMAND

/status -> Semua status termasuk data transfer
/cpu -> Cek beban CPU
/ram -> Cek sisa RAM
/network -> Cek kuota data keluar masuk
/log -> 10 baris log terakhir
/apache -> Cek web server apache"
;;
esac

done
fi
sleep 2
done