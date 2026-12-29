"""V-02 : dumps hexadécimaux de preuve (LECTURE SEULE). Usage : python -I hexdump_ai.py <fichier.ai>..."""
import struct, sys


def hx(b, start, count):
    out = []
    for i in range(start, min(len(b), start + count), 16):
        row = b[i:min(len(b), start + count, i + 16)]
        out.append('%08X  %s' % (i, ' '.join('%02X' % c for c in row)))
    return '\n'.join(out)


for f in sys.argv[1:]:
    b = open(f, 'rb').read()
    v, n, lap, sc = struct.unpack_from('<4i', b, 0)
    ex_off = 16 + 20 * n
    tail = ex_off + 4 + 72 * n
    print('=' * 78)
    print(f)
    print('taille %d o ; version %d ; N %d ; lapTime %d ; sampleCount %d' % (len(b), v, n, lap, sc))
    print('-- en-tête + point 0 (x, y, z, length, id) + point 1')
    print(hx(b, 0, 56))
    print('-- extraCount à 0x%X puis extra[0] (18 float32)' % ex_off)
    print(hx(b, ex_off, 4 + 72))
    if tail + 4 <= len(b):
        (hg,) = struct.unpack_from('<i', b, tail)
        print('-- bloc de fin à 0x%X : hasGrid = %d' % (tail, hg))
        print(hx(b, tail, 4 + (60 if hg == 1 else 0)))
        if hg == 1:
            h = struct.unpack_from('<6fifi', b, tail + 4)
            print('   max=(%.3f, %.3f, %.3f) min=(%.3f, %.3f, %.3f) k=%d pas=%.1f nx=%d' % h)
            (nz,) = struct.unpack_from('<i', b, tail + 4 + 36)
            (c0,) = struct.unpack_from('<i', b, tail + 4 + 40)
            # La variante (imbriquée ou plate) ne se lit pas dans l'en-tête : voir ai_inventaire.csv, colonne gridVariant.
            print('   int32 après nx = %d (nz de la colonne 0 en grille imbriquée, nz commun en grille plate)' % nz)
            print('   première cellule : count=%d indices=%s' % (c0, struct.unpack_from('<%di' % c0, b, tail + 4 + 44)))
        print('-- 32 derniers octets')
        print(hx(b, max(0, len(b) - 32), 32))
    else:
        print('-- fichier tronqué : le bloc extra attendu dépasse la taille du fichier')
