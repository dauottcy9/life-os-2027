#!/usr/bin/env python3
"""Installer ou renouveler le projet configuré dans Xcode sur un iPad jumelé."""
from pathlib import Path
import json, plistlib, subprocess, sys, re, tempfile
project = Path(__file__).resolve().parent / 'LifeOS.xcodeproj'
build = ['xcodebuild', '-project', str(project), '-scheme', 'LifeOS',
         '-configuration', 'Release', '-disableAutomaticPackageResolution']

def signing(directory):
    settings = subprocess.run(
        build + ['-destination', 'generic/platform=iOS', '-derivedDataPath', str(directory / 'BuildData'),
                 '-showBuildSettings', '-json'],
        check=True, stdout=subprocess.PIPE, stderr=subprocess.PIPE)
    entries = [item['buildSettings'] for item in json.loads(settings.stdout) if item['target'] == 'LifeOS']
    if len(entries) != 1:
        raise SystemExit('Vérifie la cible LifeOS dans Xcode.')
    return entries[0].get('PRODUCT_BUNDLE_IDENTIFIER', ''), entries[0].get('DEVELOPMENT_TEAM', '')

def device_info(directory, command):
    target = directory / 'ipad.json'
    subprocess.run(['xcrun', 'devicectl'] + command + ['--timeout','30','--quiet','--json-output',str(target)],check=True)
    return json.loads(target.read_text())['result']
def main():
    if not (project.parent.parent / 'index.html').is_file():
        raise SystemExit('Télécharge le projet complet. Le fichier index.html doit se trouver au-dessus du dossier ipad.')
    with tempfile.TemporaryDirectory(prefix='LifeOS-iPad-') as tmp:
        folder=Path(tmp)
        bundle, team = signing(folder)
        unique = re.fullmatch(r'[A-Za-z0-9-]+(?:\.[A-Za-z0-9-]+)+', bundle) and not bundle.startswith('org.example.')
        signed = bool(re.fullmatch(r'[A-Z0-9]{10}', team))
        print('Identifiant de l’app —', bundle if unique else 'à personnaliser dans Local.xcconfig ou Xcode')
        print('Équipe Apple —', 'sélectionnée' if signed else 'à sélectionner dans Xcode')
        if not (unique and signed) and '--check' not in sys.argv:
            raise SystemExit('Choisis un identifiant unique et une équipe dans Xcode → LifeOS → Signing & Capabilities.')
        devices=device_info(folder,['list','devices'])['devices']
        candidates=[d for d in devices if d['hardwareProperties'].get('reality')=='physical' and d['hardwareProperties'].get('productFamily')=='iPad' and d['connectionProperties'].get('pairingState')=='paired']
        if len(candidates)!=1:
            raise SystemExit('Branche et déverrouille ton iPad. Si plusieurs iPad sont jumelés, sélectionne le bon dans Xcode et tape ⌘R.')
        target=candidates[0]['identifier']
        current=device_info(folder,['device','info','details','--device',target])
        if current['deviceProperties'].get('developerModeStatus')!='enabled':
            raise SystemExit('Le mode développeur de cet iPad doit être activé pour lancer une app de développement.')
        label=current['hardwareProperties'].get('marketingName','iPad')
        udid=current['hardwareProperties']['udid']
        print('Appareil connecté —',label)
        if '--check' in sys.argv: return
        print('Xcode pourra enregistrer cet iPad auprès de ton équipe Apple et actualiser les profils de signature.')
        if input('Installer ou renouveler Life OS sur cet iPad avec ton équipe Apple ? [o/N] ').strip().lower() not in ('o','oui'): return
        print('Compilation et signature avec Xcode…')
        subprocess.run(build + ['-destination','platform=iOS,id='+udid,'-derivedDataPath',str(folder/'BuildData'),'-allowProvisioningUpdates','-allowProvisioningDeviceRegistration','-quiet','build'],check=True)
        app=folder/'BuildData/Build/Products/Release-iphoneos/LifeOS.app'
        info=plistlib.loads((app/'Info.plist').read_bytes())
        if info.get('CFBundleIdentifier') != bundle or not (app/'embedded.mobileprovision').is_file():
            raise SystemExit('Vérifie l’identifiant et le profil Apple utilisés pour cette app.')
        if not (app/'index.html').is_file():
            raise SystemExit('La cible LifeOS doit inclure index.html dans Copy Bundle Resources.')
        subprocess.run(['codesign','--verify','--strict',str(app)],check=True)
        subprocess.run(['xcrun','devicectl','device','install','app','--device',target,str(app),'--timeout','120'],check=True)
        print('Life OS est installé. Garde ton iPad déverrouillé.')
        subprocess.run(['xcrun','devicectl','device','process','launch','--device',target,bundle,'--timeout','60'],check=True)
        print('Life OS est lancé.')
if __name__=='__main__':
    try: main()
    except (subprocess.CalledProcessError, KeyError, OSError, ValueError):
        print('Le Mac ne peut pas terminer cette étape. Vérifie la connexion de l’iPad et ton compte dans Xcode.')
        sys.exit(1)
