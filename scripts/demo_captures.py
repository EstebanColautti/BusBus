"""Capturas de demostración de todas las pantallas con datos reales.

Compila la app con el catálogo real embebido, la instala desde cero en un simulador, corre
`JourneyTests/testDemoTour` (la app sin modos de prueba) y, cuando empieza el viaje, mueve el GPS
simulado por los tramos que planeó la app: caminata, espera, ruta y bajada. Al final exporta las
capturas en orden a un ZIP.

    python3 scripts/demo_captures.py --device <UDID> [--destination "Plaza Río Tijuana"]
"""
import argparse
import json
import math
import shutil
import subprocess
import sys
import threading
import time
import unicodedata
import zipfile
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
BUNDLE = 'com.estebancolautti.rutastijuana'
ORIGIN = '32.5062331,-117.0359802'


def meters(a, b):
    lat = math.radians((a[0] + b[0]) / 2)
    dx = math.radians(b[1] - a[1]) * math.cos(lat) * 6371000
    dy = math.radians(b[0] - a[0]) * 6371000
    return math.hypot(dx, dy)


def play(device, points, speed):
    """Recorre los puntos a la velocidad dada y espera a que termine."""
    if len(points) < 2:
        return
    lines = '\n'.join(f'{lat:.7f},{lon:.7f}' for lat, lon in points) + '\n'
    subprocess.run(['xcrun', 'simctl', 'location', device, 'start', f'--speed={speed}', '--interval=1', '-'],
                   input=lines, text=True, check=True, capture_output=True)
    length = sum(meters(a, b) for a, b in zip(points, points[1:]))
    time.sleep(length / speed + 3)


def wait_for(path, timeout):
    end = time.time() + timeout
    while time.time() < end:
        if path.exists():
            return True
        time.sleep(1)
    return False


def drive(device, log):
    """Las caminatas las confirma la prueba con su botón; aquí solo se recorre el tramo en ruta."""
    trip_path = None
    while trip_path is None or not trip_path.exists():
        time.sleep(1)
        container = subprocess.run(['xcrun', 'simctl', 'get_app_container', device, BUNDLE, 'data'],
                                   capture_output=True, text=True).stdout.strip()
        if container:
            trip_path = Path(container) / 'Documents' / 'demo-trip.json'
    time.sleep(1)
    shutil.copy(trip_path, Path(log.output) / 'trip.json')
    legs = json.loads(trip_path.read_text())
    log('Viaje: ' + ', '.join(f"{leg['kind']} {sum(meters(a, b) for a, b in zip(leg['points'], leg['points'][1:])):.0f} m" for leg in legs))
    ride = next((leg for leg in legs if leg['kind'] == 'ride'), None)
    if ride is None:
        return
    points = [tuple(p) for p in ride['points']]
    signals = Path(log.output) / 'en-vivo'
    if wait_for(signals / 'en-parada', 900):
        subprocess.run(['xcrun', 'simctl', 'location', device, 'set', f'{points[0][0]:.7f},{points[0][1]:.7f}'], check=True)
        log('En la parada')
    if wait_for(signals / 'a-bordo', 300):
        time.sleep(6)  # captura «En la ruta» antes de moverse
        play(device, points, 11.0)
        log('Tramo en ruta recorrido')


DEMO = ROOT / 'build' / 'demo'
APPROVED = DEMO / 'aprobadas'
ORDER = DEMO / 'orden.txt'


def nfc(text):
    """Los nombres de archivo pueden llegar con los acentos descompuestos (NFD)."""
    return unicodedata.normalize('NFC', text)


def approve(names, run):
    """Copia a «aprobadas» las capturas revisadas de una pasada (por nombre, sin número)."""
    APPROVED.mkdir(parents=True, exist_ok=True)
    live = Path(run) / 'en-vivo'
    shots = {nfc(path.stem[4:]): path for path in live.glob('[0-9][0-9][0-9] *.png')}
    for name in names:
        source = shots.get(nfc(name))
        if source is None:
            print('No está en la pasada:', name)
            continue
        shutil.copy(source, APPROVED / f'{nfc(name)}.png')
    print(len(list(APPROVED.glob('*.png'))), 'aprobadas')


def build_zip():
    """ZIP con las aprobadas, numeradas según el orden del recorrido."""
    order = [nfc(line.strip()) for line in ORDER.read_text().splitlines() if line.strip()] if ORDER.exists() else []
    files = {nfc(path.stem): path for path in APPROVED.glob('*.png')}
    approved = set(files)
    ordered = [name for name in dict.fromkeys(order) if name in approved] + sorted(approved - set(order))
    archive = DEMO / 'BusBus-capturas.zip'
    with zipfile.ZipFile(archive, 'w', zipfile.ZIP_DEFLATED) as zipped:
        for number, name in enumerate(ordered, 1):
            zipped.write(files[name], f"BusBus-capturas/{number:02d} {name.replace(':', ' -')}.png")
    print(f'{len(ordered)} capturas en {archive}')
    missing = [name for name in dict.fromkeys(order) if name not in approved]
    if missing:
        print('Sin aprobar:', ', '.join(missing))


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument('--device')
    parser.add_argument('--destination', default='Plaza Río Tijuana')
    parser.add_argument('--skip-build', action='store_true')
    parser.add_argument('--probe', action='store_true', help='Solo bienvenida y permiso de ubicación')
    parser.add_argument('--approve', nargs='+', metavar='NOMBRE', help='Aprueba capturas de --run')
    parser.add_argument('--run', help='Carpeta de la pasada para --approve')
    parser.add_argument('--zip', action='store_true', help='Arma el ZIP con las aprobadas')
    args = parser.parse_args()
    if args.approve:
        approve(args.approve, args.run)
        return 0
    if args.zip:
        build_zip()
        return 0

    # Cada pasada en su carpeta: nunca se borra una pasada anterior ni las aprobadas.
    output = DEMO / 'pasadas' / time.strftime('%Y%m%d-%H%M%S')
    output.mkdir(parents=True)
    APPROVED.mkdir(parents=True, exist_ok=True)
    (DEMO / 'ultima').unlink(missing_ok=True)
    (DEMO / 'ultima').symlink_to(output)
    derived = ROOT / 'build' / 'demo-derived'
    result = output / 'Demo.xcresult'
    def log(text):
        print(time.strftime('%H:%M:%S'), text, flush=True)
    log.output = output
    shots_live = output / 'en-vivo'
    shots_live.mkdir()
    have = output / 'aprobadas.txt'
    have.write_text('\n'.join(sorted(path.stem for path in APPROVED.glob('*.png'))) + '\n')
    log(f'Pasada en {output} · {len(have.read_text().splitlines())} pantallas ya aprobadas')

    destination = ['-project', 'BusBus.xcodeproj', '-scheme', 'BusBus',
                   '-destination', f'platform=iOS Simulator,id={args.device}', '-derivedDataPath', str(derived)]
    if not args.skip_build:
        log('Compilando con el catálogo real')
        subprocess.run(['xcodebuild', 'build-for-testing', *destination, 'CATALOG_FIXTURE=NO'],
                       cwd=ROOT, check=True, stdout=open(output / 'build.log', 'w'), stderr=subprocess.STDOUT)

    device = args.device
    subprocess.run(['xcrun', 'simctl', 'uninstall', device, BUNDLE], capture_output=True)
    subprocess.run(['xcrun', 'simctl', 'privacy', device, 'reset', 'all', BUNDLE], capture_output=True)
    if 'Permiso de ubicación' in have.read_text().splitlines():
        # Su captura ya está aprobada: se concede de antemano y el recorrido no depende de ese diálogo.
        # Solo se conserva si la app ya está instalada: se instala antes de concederlo.
        app_bundle = derived / 'Build' / 'Products' / 'Debug-iphonesimulator' / 'BusBus.app'
        subprocess.run(['xcrun', 'simctl', 'install', device, str(app_bundle)], check=True)
        subprocess.run(['xcrun', 'simctl', 'privacy', device, 'grant', 'location-always', BUNDLE], check=True)
    subprocess.run(['xcrun', 'simctl', 'ui', device, 'appearance', 'light'], capture_output=True)
    subprocess.run(['xcrun', 'simctl', 'status_bar', device, 'override', '--time', '9:41', '--dataNetwork', '5g',
                    '--wifiMode', 'active', '--wifiBars', '3', '--cellularMode', 'active', '--cellularBars', '4',
                    '--batteryState', 'charged', '--batteryLevel', '100'], check=True)
    subprocess.run(['xcrun', 'simctl', 'location', device, 'set', ORIGIN], check=True)

    threading.Thread(target=drive, args=(device, log), daemon=True).start()
    log('Recorriendo pantallas')
    env = {'TEST_RUNNER_DEMO_TOUR': '1', 'TEST_RUNNER_DEMO_SHOTS_DIR': str(shots_live),
           'TEST_RUNNER_DEMO_HAVE_FILE': str(have), 'TEST_RUNNER_DEMO_DESTINATION': args.destination}
    if args.probe:
        env['TEST_RUNNER_DEMO_PROBE'] = '1'
    test = subprocess.run(['xcodebuild', 'test-without-building', *destination, '-resultBundlePath', str(result),
                           '-only-testing:BusBusUITests/JourneyTests/testDemoTour'],
                          cwd=ROOT, env={**__import__('os').environ, **env},
                          stdout=open(output / 'test.log', 'w'), stderr=subprocess.STDOUT)
    log(f'Recorrido terminado (código {test.returncode})')
    # El orden de una pasada completa queda como referencia del ZIP.
    order = shots_live / 'orden.txt'
    if test.returncode == 0 and order.exists() and not args.probe:
        shutil.copy(order, ORDER)
    log(f"{len(list(shots_live.glob('*.png')))} capturas nuevas en {shots_live}")
    subprocess.run(['xcrun', 'simctl', 'location', device, 'set', ORIGIN], capture_output=True)
    return 0 if test.returncode == 0 else 1


if __name__ == '__main__':
    sys.exit(main())
