"""V-03 : statistiques des 18 champs « extra » et cohérence avec la géométrie (LECTURE SEULE)."""
import math, struct, sys
NAMES = ['speed', 'gas', 'brake', 'obsoleteLatG', 'radius', 'sideLeft', 'sideRight', 'camber',
         'direction', 'normal.x', 'normal.y', 'normal.z', 'length', 'forward.x', 'forward.y',
         'forward.z', 'tag', 'grade']
for f in sys.argv[1:]:
    b = open(f, 'rb').read()
    n = struct.unpack_from('<i', b, 4)[0]
    pts = [struct.unpack_from('<4fi', b, 16 + 20 * i) for i in range(n)]
    o = 16 + 20 * n + 4
    ex = [struct.unpack_from('<18f', b, o + 72 * i) for i in range(n)]
    print('==', f, 'n', n)
    seg = [math.dist(pts[i][:3], pts[i + 1][:3]) for i in range(n - 1)]
    cum = [0.0]
    for s in seg: cum.append(cum[-1] + s)
    close = math.dist(pts[-1][:3], pts[0][:3])
    print('  point.length first/last %.3f %.3f ; cumul 3D %.3f ; fermeture %.3f m' % (pts[0][3], pts[-1][3], cum[-1], close))
    print('  max |point.length - cumul| = %.4f' % max(abs(pts[i][3] - cum[i]) for i in range(n)))
    print('  pas moyen %.3f min %.3f max %.3f' % (sum(seg) / len(seg), min(seg), max(seg)))
    for j, nm in enumerate(NAMES):
        col = [e[j] for e in ex]
        print('  %-13s min %12.5g  max %12.5g  moy %12.5g' % (nm, min(col), max(col), sum(col) / n))
    # forward vs direction 3D normalisée vers le point suivant
    dots = []
    for i in range(n - 1):
        d = [pts[i + 1][k] - pts[i][k] for k in range(3)]
        L = math.hypot(*d) or 1
        dots.append(sum(d[k] / L * ex[i][13 + k] for k in range(3)))
    print('  forward·(p[i+1]-p[i]) min %.5f moy %.5f' % (min(dots), sum(dots) / len(dots)))
    # direction comparé à atan2 du cap
    dif = []
    for i in range(n - 1):
        dx, dz = pts[i + 1][0] - pts[i][0], pts[i + 1][2] - pts[i][2]
        dif.append((ex[i][8], math.degrees(math.atan2(dx, dz)), math.atan2(dx, dz)))
    print('  direction vs atan2(dx,dz) [3 premiers]:', [tuple(round(v, 4) for v in t) for t in dif[:3]])
    # radius vs rayon du cercle circonscrit (xz)
    def circ(a, b2, c):
        ax, az, bx, bz, cx, cz = a[0], a[2], b2[0], b2[2], c[0], c[2]
        A = math.dist((ax, az), (bx, bz)); B = math.dist((bx, bz), (cx, cz)); C = math.dist((ax, az), (cx, cz))
        area = abs((bx - ax) * (cz - az) - (cx - ax) * (bz - az)) / 2
        return A * B * C / (4 * area) if area > 1e-9 else float('inf')
    samp = [(ex[i][4], circ(pts[i - 1], pts[i], pts[i + 1])) for i in range(1, n - 1, max(1, n // 6))]
    print('  radius vs rayon circonscrit (échantillon):', [(round(a, 1), round(c, 1)) for a, c in samp])
    # speed: m/s plausible ? max en km/h
    print('  speed max *3.6 = %.1f km/h' % (max(e[0] for e in ex) * 3.6))
