#!/usr/bin/env bash
# Installed as /usr/local/sbin/vpseal-docker-firewall, run by vpseal-docker-firewall.service.
#
# Why: ports published by Docker bypass UFW (Docker writes its own iptables rules).
# This script closes that gap: from the Internet, containers are only reachable on
# 80/tcp, 443/tcp and 443/udp (Traefik). Any other published port is dropped, even by mistake.
#
# Rules live in their own chain (VPSEAL-DOCKER), rebuilt on each run, jumped to from DOCKER-USER.
# fail2ban adds its own jumps to DOCKER-USER: both coexist.
set -euo pipefail

CHAIN=VPSEAL-DOCKER
IFACE="${1:-$(ip route show default | awk '{print $5; exit}')}"   # public interface (e.g. ens6)
[[ -n "$IFACE" ]] || { echo "Public interface not found" >&2; exit 1; }

# Docker creates DOCKER-USER at startup; wait for it
for _ in $(seq 1 30); do iptables -nL DOCKER-USER >/dev/null 2>&1 && break; sleep 1; done

iptables -N "$CHAIN" 2>/dev/null || iptables -F "$CHAIN"
iptables -A "$CHAIN" -m conntrack --ctstate RELATED,ESTABLISHED -j RETURN   # replies
iptables -A "$CHAIN" ! -i "$IFACE" -j RETURN                                 # internal / outgoing traffic
iptables -A "$CHAIN" -p tcp -m multiport --dports 80,443 -j RETURN           # Traefik
iptables -A "$CHAIN" -p udp --dport 443 -j RETURN                            # Traefik HTTP/3
iptables -A "$CHAIN" -j DROP                                                 # everything else

iptables -C DOCKER-USER -j "$CHAIN" 2>/dev/null || iptables -I DOCKER-USER 1 -j "$CHAIN"
echo "Docker firewall applied on $IFACE"
