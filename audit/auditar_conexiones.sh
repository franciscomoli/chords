#!/bin/bash

# =============================================================================
# Script de Auditoría de Conexiones para macOS
# =============================================================================
# Uso: sudo bash auditar_conexiones.sh
# =============================================================================

# --- Configuración de colores para una lectura más fácil ---
VERDE='\033[0;32m'
ROJO='\033[0;31m'
AMARILLO='\033[1;33m'
AZUL='\033[0;34m'
NC='\033[0m' # Sin color

# --- Comprobación de privilegios de root ---
if [[ $EUID -ne 0 ]]; then
   echo -e "${ROJO}[!] Este script debe ejecutarse con sudo para ver todos los procesos.${NC}"
   echo "    Uso: sudo bash $0"
   exit 1
fi

echo -e "${AZUL}=====================================================================${NC}"
echo -e "${AZUL}   AUDITORÍA DE CONEXIONES DE RED EN macOS - $(date)   ${NC}"
echo -e "${AZUL}=====================================================================${NC}"

# =============================================================================
# 1. CONEXIONES ESTABLECIDAS (TCP) CON MAPEO A PROCESO
# =============================================================================
echo -e "\n${AMARILLO}[+] Conexiones TCP establecidas (Proceso / PID / Usuario / Local -> Remoto):${NC}"
echo "---------------------------------------------------------------------"

# -n: no resolver DNS, -P: no resolver nombres de puertos, -iTCP: solo TCP
# -sTCP:ESTABLISHED: solo conexiones establecidas
lsof -nP -iTCP -sTCP:ESTABLISHED | awk '
    BEGIN {
        printf "%-20s %-8s %-10s %-25s %s\n", "COMANDO", "PID", "USUARIO", "DIRECCIÓN LOCAL", "DIRECCIÓN REMOTA"
        print "----------------------------------------------------------------------------------------------------"
    }
    NR>1 {
        # lsof muestra: COMMAND PID USER FD TYPE DEVICE SIZE/OFF NODE NAME
        # NAME contiene "local->remote" o solo "local" para LISTEN
        cmd=$1; pid=$2; user=$3; name=$9;
        # Si el nombre contiene "->", separamos local y remoto
        if (name ~ /->/) {
            split(name, parts, "->");
            local = parts[1];
            remote = parts[2];
            printf "%-20s %-8s %-10s %-25s %s\n", cmd, pid, user, local, remote
        } else {
            # Para conexiones sin flecha (raro en ESTABLISHED, pero por si acaso)
            printf "%-20s %-8s %-10s %-25s %s\n", cmd, pid, user, name, "(sin conexión remota)"
        }
    }
'

# =============================================================================
# 2. ANÁLISIS DE POSIBLES CONEXIONES ENTRANTES (SERVICIOS A LA ESCUCHA)
# =============================================================================
echo -e "\n${AMARILLO}[+] Puertos en escucha (posibles servicios entrantes):${NC}"
echo "---------------------------------------------------------------------"
lsof -nP -iTCP -sTCP:LISTEN | awk '
    BEGIN {
        printf "%-25s %-8s %-10s %-25s %s\n", "COMANDO", "PID", "USUARIO", "DIRECCIÓN LOCAL", "ESTADO"
        print "----------------------------------------------------------------------------------------------------"
    }
    NR>1 {
        cmd=$1; pid=$2; user=$3; name=$9;
        # En LISTEN, el nombre suele ser solo la dirección local
        printf "%-25s %-8s %-10s %-25s %s\n", cmd, pid, user, name, "ESCUCHANDO"
    }
'

# =============================================================================
# 3. DETECCIÓN DE SSH ENTRANTE Y SALIENTE
# =============================================================================
echo -e "\n${AMARILLO}[+] Comprobación de actividad SSH:${NC}"
echo "---------------------------------------------------------------------"

# Buscar procesos sshd (servidor SSH - conexiones entrantes)
SSHD_PIDS=$(pgrep -x "sshd" 2>/dev/null)
if [[ -n "$SSHD_PIDS" ]]; then
    echo -e "${ROJO}[!] Se encontraron procesos 'sshd' (servidor SSH) activos:${NC}"
    ps -fp $SSHD_PIDS
    echo -e "${ROJO}[!] Esto indica que el servicio SSH está activo y podría aceptar conexiones entrantes.${NC}"
else
    echo -e "${VERDE}[OK] No se encontraron procesos 'sshd' activos. El servicio SSH parece estar deshabilitado.${NC}"
fi

# Buscar conexiones establecidas al puerto 22 (SSH)
SSH_CONNS=$(lsof -nP -iTCP:22 -sTCP:ESTABLISHED 2>/dev/null)
if [[ -n "$SSH_CONNS" ]]; then
    echo -e "${ROJO}[!] Se encontraron conexiones establecidas en el puerto 22 (SSH):${NC}"
    echo "$SSH_CONNS"
    echo -e "${AMARILLO}[i] Si no reconoces estas conexiones, podrían ser intentos de acceso no autorizado.${NC}"
else
    echo -e "${VERDE}[OK] No hay conexiones SSH establecidas en el puerto 22.${NC}"
fi

# Ver usuarios conectados (incluye sesiones SSH)
USERS_LOGGED=$(who)
if [[ -n "$USERS_LOGGED" ]]; then
    echo -e "\n${AMARILLO}[i] Usuarios con sesiones activas (who):${NC}"
    echo "$USERS_LOGGED"
else
    echo -e "${VERDE}[OK] No hay otros usuarios con sesiones activas.${NC}"
fi

# =============================================================================
# 4. BÚSQUEDA DE INDICADORES DE COMPROMISO (TROYANOS / MALWARE)
# =============================================================================
echo -e "\n${AMARILLO}[+] Búsqueda de conexiones sospechosas (posibles troyanos):${NC}"
echo "---------------------------------------------------------------------"

# 4.1. Procesos con conexiones desde directorios temporales (común en malware)
echo -e "${AZUL}[*] Procesos con conexiones de red ejecutándose desde /tmp o /var/tmp:${NC}"
lsof -nP -i 2>/dev/null | grep -E '/tmp|/var/tmp' | awk '{print $1, $2, $3, $9}' | sort -u
if [[ $? -ne 0 ]]; then
    echo -e "${VERDE}[OK] No se encontraron procesos con conexiones desde directorios temporales.${NC}"
fi

# 4.2. Buscar procesos con nombres comúnmente asociados a shells inversos o herramientas de red sospechosas
echo -e "\n${AZUL}[*] Procesos con nombres potencialmente sospechosos (nc, ncat, socat, python -c, perl, ruby):${NC}"
lsof -nP -i 2>/dev/null | awk 'NR>1 {print $1}' | sort -u | grep -Ei '^(nc|ncat|socat|python|perl|ruby)$' | while read -r proc; do
    echo -e "${ROJO}[!] Proceso '$proc' tiene conexiones de red activas.${NC}"
    lsof -nP -i -a -c "$proc" 2>/dev/null | head -5
done
if [[ -z "$(lsof -nP -i 2>/dev/null | awk 'NR>1 {print $1}' | sort -u | grep -Ei '^(nc|ncat|socat|python|perl|ruby)$')" ]]; then
    echo -e "${VERDE}[OK] No se encontraron procesos con estos nombres realizando conexiones.${NC}"
fi

# 4.3. Conexiones a puertos remotos inusuales (fuera de los comunes 80, 443, 22, 53, etc.)
echo -e "\n${AZUL}[*] TODAS Conexiones establecidas a puertos remotos poco comunes (posible C2):${NC}"
lsof -nP -iTCP -sTCP:ESTABLISHED 2>/dev/null | awk '
    NR>1 {
        name=$9;
        if (name ~ /->/) {
            split(name, parts, "->");
            remote = parts[2];
            # Extraer el puerto remoto
            n=split(remote, addr, ":");
            port=addr[n];
            # Lista de puertos comunes (80, 443, 22, 53, 123, 3389, etc.)
            if (port !~ /^(80|443|22|53|123|3389|8080|8443)$/) {
                printf "%-20s %-8s %-25s %s\n", $1, $2, parts[1], remote;
            }
        }
    }
'
if [[ $? -ne 0 ]]; then
    echo -e "${VERDE}[OK] No se detectaron conexiones a puertos remotos inusuales.${NC}"
fi

# 4.3.1 Conexiones a puertos remotos inusuales (fuera de los comunes 80, 443, 22, 53, etc.)
echo -e "\n${AZUL}[*] FiLTRADA SEGURA Conexiones establecidas a puertos remotos poco comunes (posible C2):${NC}"
lsof -nP -iTCP -sTCP:ESTABLISHED 2>/dev/null | awk '
    NR>1 {
        cmd=$1; pid=$2; name=$9;
        if (name !~ /->/) next;

        split(name, parts, "->");
        local = parts[1];
        remote = parts[2];

        # 1) Ignorar loopback (127.0.0.1 <-> 127.0.0.1)
        if (local ~ /^127\./ && remote ~ /^127\./) next;

        # 2) Extraer puerto remoto (funciona con IPv4, IPv6 y nombres)
        n = split(remote, addr, ":");
        port = addr[n];

        # 3) Whitelist de puertos legítimos habituales
        if (port ~ /^(80|443|22|53|123|993|995|587|465|5223|5228|5229|8008|8009|3389|8080|8443)$/) next;

        printf "%-20s %-8s %-25s %s\n", cmd, pid, local, remote;
    }
'

# =============================================================================
# 5. RESUMEN Y RECOMENDACIONES
# =============================================================================
echo -e "\n${AZUL}=====================================================================${NC}"
echo -e "${AMARILLO}[i] RECOMENDACIONES DE SEGURIDAD:${NC}"
echo "    - Si no utilizas SSH, desactívalo en 'Preferencias del Sistema' > 'Compartir' > 'Inicio de sesión remoto'."
echo "    - Revisa cualquier proceso o conexión que no reconozcas. Puedes buscar el PID en el Monitor de Actividad."
echo "    - Para un análisis más profundo, puedes usar herramientas como Little Snitch (firewall de aplicaciones) o BlockBlock."
echo -e "${AZUL}=====================================================================${NC}"
