#!/usr/bin/env python3
"""
Script independiente para medir CPU, memoria (RSS) y tráfico de red de Remoto
al comparar modos de calidad (por ejemplo, 'alta' / 'automatica' vs 'ahorro').

Solo usa la biblioteca estándar de Python 3 (Linux /proc). No modifica la app.
Nota: /proc/net/dev contabiliza el tráfico total de la interfaz elegida
(incluyendo otros programas que usen esa misma interfaz).
"""

import argparse
import csv
import os
import sys
import time
from datetime import datetime
from pathlib import Path


def detectar_pid(nombre: str = "remoto") -> int:
    """Busca el primer PID cuyo /proc/<pid>/comm coincide con [nombre]."""
    for entry in os.listdir("/proc"):
        if not entry.isdigit():
            continue
        pid = int(entry)
        if pid == os.getpid():
            continue
        try:
            comm = Path(f"/proc/{pid}/comm").read_text(encoding="utf-8").strip()
            if comm == nombre:
                return pid
        except OSError:
            continue
    raise RuntimeError(
        f"No se encontró un proceso '{nombre}' activo. Pasa --pid <PID> manualmente."
    )


def leer_cpu_proceso_seg(pid: int) -> float:
    stat = Path(f"/proc/{pid}/stat").read_text(encoding="utf-8")
    # El nombre del proceso entre paréntesis puede contener espacios.
    resto = stat.rsplit(")", 1)[1].split()
    utime = int(resto[11])
    stime = int(resto[12])
    ticks = os.sysconf(os.sysconf_names["SC_CLK_TCK"])
    return (utime + stime) / ticks


def leer_rss_mb(pid: int) -> float:
    for line in Path(f"/proc/{pid}/status").read_text(encoding="utf-8").splitlines():
        if line.startswith("VmRSS:"):
            kb = int(line.split()[1])
            return kb / 1024.0
    return 0.0


def leer_red_bytes(interfaz: str) -> tuple[int, int]:
    """Devuelve (rx_bytes, tx_bytes) acumulados de la interfaz indicada."""
    for line in Path("/proc/net/dev").read_text(encoding="utf-8").splitlines()[2:]:
        if ":" not in line:
            continue
        iface, data = line.split(":", 1)
        if iface.strip() == interfaz:
            cols = data.split()
            return int(cols[0]), int(cols[8])
    raise RuntimeError(
        f"No se encontró la interfaz de red '{interfaz}' en /proc/net/dev."
    )


def detectar_interfaz_defecto() -> str:
    """Prefiere tailscale0 si existe; si no, la primera interfaz activa no-lo."""
    disponibles = []
    for line in Path("/proc/net/dev").read_text(encoding="utf-8").splitlines()[2:]:
        if ":" not in line:
            continue
        iface = line.split(":", 1)[0].strip()
        if iface == "tailscale0":
            return "tailscale0"
        if iface != "lo":
            disponibles.append(iface)
    return disponibles[0] if disponibles else "lo"


def cmd_medir(args: argparse.Namespace) -> None:
    pid = args.pid or detectar_pid(args.proceso)
    interfaz = args.interfaz or detectar_interfaz_defecto()
    duracion = max(1, args.duracion)

    print(
        f"Midiendo PID={pid} ({args.etiqueta}) durante {duracion}s "
        f"en interfaz '{interfaz}' (incluye tráfico de otros programas en esa interfaz)..."
    )

    t_inicio = time.monotonic()
    t_prev = t_inicio
    cpu_prev = leer_cpu_proceso_seg(pid)
    rx_ini, tx_ini = leer_red_bytes(interfaz)

    muestras_cpu: list[float] = []
    muestras_rss: list[float] = []

    for i in range(duracion):
        time.sleep(1.0)
        t_now = time.monotonic()
        try:
            cpu_now = leer_cpu_proceso_seg(pid)
            rss_now = leer_rss_mb(pid)
        except OSError:
            print(
                f"[ERROR] El proceso {pid} terminó en el segundo {i + 1}. "
                "Medición descartada; no se guardó en el CSV.",
                file=sys.stderr,
            )
            sys.exit(1)
        dt = max(1e-6, t_now - t_prev)
        cpu_pct = ((cpu_now - cpu_prev) / dt) * 100.0
        muestras_cpu.append(max(0.0, cpu_pct))
        muestras_rss.append(rss_now)
        cpu_prev = cpu_now
        t_prev = t_now

    t_fin = time.monotonic()
    segundos_reales = max(1e-6, t_fin - t_inicio)
    rx_fin, tx_fin = leer_red_bytes(interfaz)
    rx_bytes = max(0, rx_fin - rx_ini)
    tx_bytes = max(0, tx_fin - tx_ini)
    total_bytes = rx_bytes + tx_bytes

    cpu_prom = sum(muestras_cpu) / len(muestras_cpu)
    cpu_max = max(muestras_cpu)
    rss_prom = sum(muestras_rss) / len(muestras_rss)
    rss_max = max(muestras_rss)
    tx_kbps = (tx_bytes * 8.0) / (segundos_reales * 1000.0)
    rx_kbps = (rx_bytes * 8.0) / (segundos_reales * 1000.0)
    total_mb = total_bytes / (1024.0 * 1024.0)

    fila = {
        "fecha": datetime.now().isoformat(timespec="seconds"),
        "etiqueta": args.etiqueta,
        "pid": pid,
        "interfaz": interfaz,
        "segundos": round(segundos_reales, 2),
        "cpu_prom_pct": round(cpu_prom, 2),
        "cpu_max_pct": round(cpu_max, 2),
        "rss_prom_mb": round(rss_prom, 2),
        "rss_max_mb": round(rss_max, 2),
        "tx_kbps": round(tx_kbps, 2),
        "rx_kbps": round(rx_kbps, 2),
        "total_mb": round(total_mb, 3),
    }

    salida = Path(args.salida)
    escribir_cabecera = not salida.exists() or salida.stat().st_size == 0
    with salida.open("a", encoding="utf-8", newline="") as f:
        writer = csv.DictWriter(f, fieldnames=list(fila.keys()))
        if escribir_cabecera:
            writer.writeheader()
        writer.writerow(fila)

    print("\n=== Resumen de medición ===")
    print(f"Etiqueta     : {fila['etiqueta']} ({fila['segundos']} s reales)")
    print(f"CPU          : {fila['cpu_prom_pct']}% prom · {fila['cpu_max_pct']}% pico")
    print(f"Memoria RSS  : {fila['rss_prom_mb']} MB prom · {fila['rss_max_mb']} MB pico")
    print(f"Red ({interfaz}): TX {fila['tx_kbps']} kbps · RX {fila['rx_kbps']} kbps · Total {fila['total_mb']} MB")
    if (tx_kbps + rx_kbps) < 50.0:
        print(
            f"[AVISO] Tráfico muy bajo en '{interfaz}' ({tx_kbps + rx_kbps:.1f} kbps). "
            "Si ambos equipos están en la misma red local, WebRTC puede estar usando "
            "Wi-Fi/Ethernet en lugar de tailscale0; prueba pasar --interfaz <nombre>."
        )
    print(f"Guardado en  : {salida}")


def cmd_comparar(args: argparse.Namespace) -> None:
    ruta = Path(args.archivo)
    if not ruta.exists():
        print(f"[ERROR] No existe el archivo: {ruta}")
        sys.exit(1)

    por_etiqueta: dict[str, list[dict]] = {}
    with ruta.open("r", encoding="utf-8", newline="") as f:
        for row in csv.DictReader(f):
            por_etiqueta.setdefault(row["etiqueta"], []).append(row)

    if not por_etiqueta:
        print("El archivo no tiene mediciones.")
        return

    print(
        f"{'Modo':<16} {'Corridas':>8} {'CPU%':>8} {'RAM MB':>9} "
        f"{'TX kbps':>10} {'RX kbps':>10} {'Total MB':>10}"
    )
    print("-" * 77)
    resumen: dict[str, float] = {}
    for etiqueta, filas in por_etiqueta.items():
        n = len(filas)
        cpu = sum(float(r["cpu_prom_pct"]) for r in filas) / n
        ram = sum(float(r["rss_prom_mb"]) for r in filas) / n
        tx = sum(float(r["tx_kbps"]) for r in filas) / n
        rx = sum(float(r["rx_kbps"]) for r in filas) / n
        tot = sum(float(r["total_mb"]) for r in filas) / n
        resumen[etiqueta.lower()] = tx + rx
        print(
            f"{etiqueta:<16} {n:>8} {cpu:>8.1f} {ram:>9.1f} "
            f"{tx:>10.1f} {rx:>10.1f} {tot:>10.3f}"
        )

    base = resumen.get("alta") or resumen.get("automatica")
    ahorro = resumen.get("ahorro")
    if base and ahorro is not None and base > 0:
        reduccion = ((base - ahorro) / base) * 100.0
        print(f"\nReducción de tasa en modo ahorro frente a referencia: {reduccion:.1f}%")


def main() -> None:
    p = argparse.ArgumentParser(
        description="Medidor externo de CPU, memoria y red para Remoto (modo ahorro vs alta)."
    )
    sub = p.add_subparsers(dest="cmd", required=True)

    pm = sub.add_parser("medir", help="Mide un periodo de uso de Remoto y guarda en CSV")
    pm.add_argument("--etiqueta", required=True, help="Nombre del modo: alta, automatica o ahorro")
    pm.add_argument("--duracion", type=int, default=60, help="Duración en segundos (por defecto 60)")
    pm.add_argument("--pid", type=int, default=0, help="PID explícito del proceso remoto")
    pm.add_argument("--proceso", default="remoto", help="Nombre del proceso si no se pasa --pid")
    pm.add_argument("--interfaz", default="", help="Interfaz de red (por defecto tailscale0 si existe)")
    pm.add_argument("--salida", default="mediciones_calidad.csv", help="Archivo CSV de salida")

    pc = sub.add_parser("comparar", help="Compara resultados acumulados en el CSV")
    pc.add_argument("archivo", nargs="?", default="mediciones_calidad.csv")

    args = p.parse_args()
    if args.cmd == "medir":
        cmd_medir(args)
    else:
        cmd_comparar(args)


if __name__ == "__main__":
    main()
