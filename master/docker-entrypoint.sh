#!/bin/bash

export SLURM_CPUS_ON_NODE=${SLURM_CPUS_ON_NODE:-$(cat /proc/cpuinfo | grep processor | wc -l)}
sudo sed -i "s/REPLACE_IT/${SLURM_CPUS_ON_NODE}/g" /etc/slurm/slurm.conf

sudo -u munge /usr/sbin/munged

# Configure msmtp (used by MailProg) from the environment. Readable only by root and
# slurm, since slurmctld sends mail as SlurmUser and the file may hold SMTP_PASSWORD.
case "${SMTP_TLS:-off}" in
	starttls) tls=$'tls on\ntls_starttls on' ;;
	on)       tls=$'tls on\ntls_starttls off' ;;
	*)        tls='tls off' ;;
esac
if [ -n "${SMTP_USER:-}" ]; then
	auth=$'auth on\nuser '"${SMTP_USER}"$'\npassword '"${SMTP_PASSWORD:-}"
else
	auth='auth off'
fi
printf '%s\n' \
	'defaults' \
	"${tls}" \
	'tls_trust_file /etc/ssl/certs/ca-certificates.crt' \
	'logfile /var/log/msmtp/msmtp.log' \
	'' \
	'account default' \
	"host ${SMTP_HOST:-mailpit}" \
	"port ${SMTP_PORT:-1025}" \
	"from ${MAIL_FROM:-slurm@slurmmaster.local}" \
	"${auth}" \
	| sudo tee /etc/msmtprc >/dev/null
sudo install -d -o slurm -g slurm /var/log/msmtp
sudo chown root:slurm /etc/msmtprc
sudo chmod 640 /etc/msmtprc

sudo service mariadb start
until sudo mariadb -e "SELECT 1" >/dev/null 2>&1; do
	sleep 1
done
sudo mariadb <<-SQL
	DROP USER IF EXISTS 'slurm'@'localhost';
	CREATE USER 'slurm'@'localhost' IDENTIFIED VIA unix_socket;
	CREATE DATABASE IF NOT EXISTS slurm_acct_db;
	GRANT ALL ON slurm_acct_db.* TO 'slurm'@'localhost';
	FLUSH PRIVILEGES;
SQL

sudo -u slurm slurmdbd
until sudo -u slurm sacctmgr -i show cluster >/dev/null 2>&1; do
	sleep 1
done
sudo -u slurm sacctmgr -i add cluster cluster >/dev/null 2>&1 || true

# -i: if the container was killed before slurmctld could save its state (e.g.
# docker kill), start anyway instead of dying on missing state files.
sudo slurmctld -i
if [ ! -f /etc/ssh/ssh_host_rsa_key ]; then
	sudo ssh-keygen -A
fi
sudo service ssh start

# Stop slurmctld cleanly on docker stop so it writes its state files and
# restarts cleanly on the next docker start.
shutdown() {
	sudo scontrol shutdown slurmctld
	while pgrep -x slurmctld >/dev/null; do
		sleep 0.5
	done
	exit 0
}
trap shutdown TERM INT

tail -f /dev/null &
wait $!
