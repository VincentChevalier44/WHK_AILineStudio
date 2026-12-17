"""Copie des fixtures (J0) : LECTURE SEULE sur l'installation, SHA-256 avant/après, provenance.

Usage : python -I copy_fixtures.py <content/tracks> <dossier fixtures>
"""
import hashlib, os, shutil, sys

TRACKS, DEST = sys.argv[1], sys.argv[2]
# (tracé relatif à content/tracks, origine, raison du choix)
SEL = [
    ('ks_laguna_seca', 'Kunos', 'tracé unique (fichiers à la racine du circuit), grille présente'),
    ('ks_brands_hatch/gp', 'Kunos', 'multi-tracés (1/2)'),
    ('ks_brands_hatch/indy', 'Kunos', 'multi-tracés (2/2), court'),
    ('ks_nordschleife/nordschleife', 'Kunos', 'très long (~20 km)'),
    ('ks_vallelunga/club_circuit', 'Kunos', 'court ; circuit dont un autre tracé a un ideal_line.ai v6'),
    ('ks_vallelunga/extended_circuit', 'Kunos', 'data/ideal_line.ai version 6 (format inconnu)'),
    ('ks_silverstone/gp', 'Kunos', 'data/ideal_line.ai version 2 (format inconnu)'),
    ('drift', 'Kunos', 'fast_lane.ai et pit_lane.ai de 12 octets (aucune ligne exploitable)'),
    ('monaco_2020', 'mod', 'pit_lane_with_grid.ai, fichiers .candidate tiers à côté'),
    ('fn_donington/layout_national', 'mod', 'variante de grille plate (nx, nz, puis nx·nz cellules), seule de ce type sur l'installation'),
    ('fn_nurburgring/nordschleife_gp_arena', 'mod', 'fast_lane.ai tronqué (1 507 328 o, bloc extra incomplet)'),
    ('pays-de-retz-2026', 'mod', 'aucune ligne IA (ai/ absent)'),
]
KEEP_AI = lambda n: n.lower().endswith('.ai')
KEEP_DATA = lambda n: n.lower() in ('ai_hints.ini', 'drs_zones.ini') or n.lower().endswith('.ai')


def sha(p):
    h = hashlib.sha256()
    with open(p, 'rb') as f:
        for chunk in iter(lambda: f.read(1 << 20), b''):
            h.update(chunk)
    return h.hexdigest()


rows = []
for rel, origin, why in SEL:
    src_layout = os.path.join(TRACKS, *rel.split('/'))
    if not os.path.isdir(src_layout):
        raise SystemExit('absent : ' + rel)
    copied = 0
    for sub, keep in (('ai', KEEP_AI), ('data', KEEP_DATA)):
        d = os.path.join(src_layout, sub)
        if not os.path.isdir(d):
            continue
        for name in sorted(os.listdir(d)):
            s = os.path.join(d, name)
            if not os.path.isfile(s) or not keep(name):
                continue
            t = os.path.join(DEST, *rel.split('/'), sub, name)
            os.makedirs(os.path.dirname(t), exist_ok=True)
            h0 = sha(s)
            shutil.copyfile(s, t)  # lit la source, n'y écrit jamais
            h1, h2 = sha(s), sha(t)
            if not (h0 == h1 == h2):
                raise SystemExit('empreinte différente : ' + s)
            rows.append((rel + '/' + sub + '/' + name, origin, os.path.getsize(t), h2, why))
            copied += 1
    if copied == 0:
        rows.append((rel + '/', origin, 0, '-', why + ' — aucun fichier IA copié'))

with open(os.path.join(DEST, 'PROVENANCE.md'), 'w', encoding='utf-8', newline='\n') as f:
    f.write('# Fixtures — provenance\n\n')
    f.write('Copies en lecture seule depuis `assettocorsa/content/tracks/` (installation de référence, CSP 0.3.2-preview2), '
            'le 17/12/2026. SHA-256 vérifié identique sur la source avant copie, sur la source après copie et sur la copie. '
            '**Ne jamais modifier ces fichiers** : les tests travaillent sur des copies temporaires.\n\n')
    f.write('| Fichier | Origine | Taille (o) | SHA-256 | Raison du choix |\n|---|---|---|---|---|\n')
    for r in rows:
        f.write('| `%s` | %s | %s | `%s` | %s |\n' % r)
print(len(rows), 'lignes ;', sum(r[2] for r in rows) // (1 << 20), 'Mo')
