"""V-02 : parcours exact (LECTURE SEULE) de tous les .ai sous content/tracks.

Hypothèse vérifiée : en-tête 4×int32, N×(3f+f+i), int32 extra, extra×18f,
puis int32 hasGrid ; si 1 : 6f (max xyz, min xyz), int32 k, f pas, int32 nx, int32 nz,
nx*nz cellules (int32 count + count×int32 index). Doit tomber pile sur la fin du fichier.
"""
import csv, math, os, struct, sys
from collections import Counter

tracks, out = sys.argv[1], sys.argv[2]
rows = []
for root, _, files in os.walk(tracks):
    for fn in files:
        if not fn.lower().endswith('.ai'):
            continue
        full = os.path.join(root, fn)
        with open(full, 'rb') as fh:
            b = fh.read()
        r = dict(path=os.path.relpath(full, tracks), size=len(b), verdict='', version='', n='',
                 lapTime='', sampleCount='', hasGrid='', k='', step='', nx='', nz='', maxIdx='',
                 idSeq='', lenMono='', nonFinite='', lenMatch='', tagVals='', gradeRange='', gridVariant='')
        try:
            if len(b) < 16:
                raise ValueError('trop court (%d o)' % len(b))
            v, n, lap, sc = struct.unpack_from('<4i', b, 0)
            r.update(version=v, n=n, lapTime=lap, sampleCount=sc)
            if v != 7:
                raise ValueError('version %d' % v)
            o = 16
            if o + 20 * n + 4 > len(b):
                raise ValueError('tronqué (points)')
            pts = [struct.unpack_from('<4fi', b, o + 20 * i) for i in range(n)]
            o += 20 * n
            (ex,) = struct.unpack_from('<i', b, o); o += 4
            if ex != n:
                raise ValueError('extra %d != n %d' % (ex, n))
            if o + 72 * ex + 4 > len(b):
                raise ValueError('tronqué (extra)')
            exs = [struct.unpack_from('<18f', b, o + 72 * i) for i in range(ex)]
            o += 72 * ex
            nf = sum(1 for p in pts for x in p[:4] if not math.isfinite(x)) + \
                 sum(1 for e in exs for x in e if not math.isfinite(x))
            r['nonFinite'] = nf
            r['idSeq'] = all(pts[i][4] == i for i in range(n))
            r['lenMono'] = all(pts[i + 1][3] >= pts[i][3] for i in range(n - 1))
            # extra.length (index 12) comparé à point.length
            r['lenMatch'] = max((abs(exs[i][12] - pts[i][3]) for i in range(n)), default=0)
            r['tagVals'] = ' '.join('%g' % t for t in sorted({e[16] for e in exs})[:6])
            g = [e[17] for e in exs]
            r['gradeRange'] = '%.3g..%.3g' % (min(g), max(g)) if g else ''
            (hg,) = struct.unpack_from('<i', b, o); o += 4
            r['hasGrid'] = hg
            if hg == 0:
                pass
            elif hg == 1:
                # Grille = 6 float (max/min), int32 k, float32 pas, puis l'une des deux variantes :
                #  - imbriquée : int32 nx ; nx × { int32 nz ; nz × cellule }
                #  - plate     : int32 nx ; int32 nz ; nx*nz × cellule
                # cellule = int32 count + count × int32 index. L'en-tête ne permet pas de les distinguer :
                # seule la variante qui tombe pile sur la fin du fichier est retenue.
                o += 24
                k, step = struct.unpack_from('<if', b, o); o += 8
                (nx,) = struct.unpack_from('<i', b, o); o += 4
                r.update(k=k, step=step, nx=nx)

                def cells(o, count, tag):
                    mx = -1
                    for c in range(count):
                        if o + 4 > len(b):
                            raise ValueError('tronqué cellule %s%d' % (tag, c))
                        (cnt,) = struct.unpack_from('<i', b, o); o += 4
                        if cnt < 0 or o + 4 * cnt > len(b):
                            raise ValueError('cellule %s%d count %d' % (tag, c, cnt))
                        if cnt:
                            mx = max(mx, max(struct.unpack_from('<%di' % cnt, b, o)))
                        o += 4 * cnt
                    return o, mx

                def nested(o):
                    mx = -1; nzs = set()
                    for x in range(nx):
                        if o + 4 > len(b):
                            raise ValueError('tronqué colonne %d' % x)
                        (nz,) = struct.unpack_from('<i', b, o); o += 4
                        if nz < 0:
                            raise ValueError('nz négatif')
                        nzs.add(nz)
                        o, m = cells(o, nz, '%d,' % x); mx = max(mx, m)
                    return o, mx, '/'.join(str(v) for v in sorted(nzs))

                def flat(o):
                    (nz,) = struct.unpack_from('<i', b, o); o += 4
                    o, mx = cells(o, nx * nz, '')
                    return o, mx, str(nz)

                done = None; errs = []
                for name, fn in (('imbriquée', nested), ('plate', flat)):
                    try:
                        o2, mx, nzs = fn(o)
                        if o2 == len(b):
                            done = (name, o2, mx, nzs); break
                        errs.append('%s : reste %d o' % (name, len(b) - o2))
                    except Exception as e:  # noqa
                        errs.append('%s : %s' % (name, e))
                if done is None:
                    raise ValueError(' ; '.join(errs))
                r['gridVariant'], o, r['maxIdx'], r['nz'] = done
            else:
                raise ValueError('hasGrid=%d' % hg)
            if o != len(b):
                raise ValueError('reste %d octets' % (len(b) - o))
            r['verdict'] = 'OK'
        except Exception as e:  # noqa
            r['verdict'] = 'KO: %s' % e
        rows.append(r)

with open(out, 'w', newline='', encoding='utf-8') as fh:
    w = csv.DictWriter(fh, fieldnames=list(rows[0].keys()))
    w.writeheader(); w.writerows(rows)
print(Counter(('OK grid=%s %s' % (r['hasGrid'], r['gridVariant'])) if r['verdict'] == 'OK' else 'KO' for r in rows))
for r in rows:
    if r['verdict'] != 'OK':
        print(r['path'], r['size'], r['verdict'])
ok = [r for r in rows if r['verdict'] == 'OK']
print('lapTime:', Counter(r['lapTime'] for r in ok).most_common(5))
print('sampleCount:', Counter(r['sampleCount'] for r in ok).most_common(5))
print('idSeq False:', sum(1 for r in ok if not r['idSeq']), ' lenMono False:', sum(1 for r in ok if not r['lenMono']))
print('nonFinite>0:', [r['path'] for r in ok if r['nonFinite']])
print('k:', Counter(r['k'] for r in ok if r['hasGrid'] == 1), ' step:', Counter(r['step'] for r in ok if r['hasGrid'] == 1))
print('maxIdx>=n:', [r['path'] for r in ok if r['hasGrid'] == 1 and r['maxIdx'] >= r['n']])
print('lenMatch max:', max(r['lenMatch'] for r in ok))
print('n min/max:', min(r['n'] for r in ok), max(r['n'] for r in ok))
print('tag:', Counter(r['tagVals'] for r in ok).most_common(6))
