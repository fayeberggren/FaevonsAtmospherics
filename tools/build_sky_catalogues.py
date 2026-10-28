#!/usr/bin/env python3
"""Builds the mod's star and deep-sky catalogues from the source catalogues.

Usage:
    build_sky_catalogues.py <bsc5.dat> <OpenNGC NGC.csv> <OpenNGC addendum.csv> <output directory>

Inputs:
    bsc5.dat     Yale Bright Star Catalogue, 5th revised edition (Hoffleit & Warren 1991), CDS catalogue V/50.
    NGC.csv,     OpenNGC by Mattia Verga (https://github.com/mattiaverga/OpenNGC), licensed CC BY-SA 4.0.
    addendum.csv

Outputs (big-endian, read by SkyCatalogues.java):
    bright_stars.bin  int count, then per star: float right ascension, float declination (degrees, J2000),
                      float V magnitude, float B-V colour index. Stars to V 6.5, where the catalogue is complete.
    deep_sky.bin      int count, then per object: byte kind, float right ascension, float declination,
                      float major and minor diameter (arcminutes), float position angle (degrees, north through east),
                      float V magnitude, float bulge fraction (galaxies), byte shape flags.
    The deep-sky file is derived from OpenNGC and is therefore licensed CC BY-SA 4.0; see SOURCES.txt.
"""

import csv
import math
import os
import re
import struct
import sys

BRIGHT_STAR_LIMIT = 6.5

GALAXY, GLOBULAR, OPEN_CLUSTER, PLANETARY, EMISSION, REFLECTION, SUPERNOVA_REMNANT = range(7)
# Shapes the sky shader draws beyond its kind's usual one: a dust lane along a galaxy's major axis; a planetary nebula
# that is a ring, an hourglass across its minor axis inside a fainter ellipse, or a disc with two dark eyes along its
# major axis; an emission nebula that is a shell, brightest along one side.
FLAG_DUST_LANE, FLAG_RING, FLAG_HOURGLASS, FLAG_EYES, FLAG_SHELL = 1, 2, 4, 8, 16

KINDS = {
    'G': GALAXY, 'GPair': GALAXY, 'GTrpl': GALAXY, 'GGroup': GALAXY,
    'GCl': GLOBULAR,
    'OCl': OPEN_CLUSTER, 'Cl+N': OPEN_CLUSTER, '*Ass': OPEN_CLUSTER,
    'PN': PLANETARY,
    'HII': EMISSION, 'Neb': EMISSION, 'EmN': EMISSION,
    'RfN': REFLECTION,
    'SNR': SUPERNOVA_REMNANT,
}

# Patrick Moore's Caldwell catalogue.
CALDWELL = [
    'NGC 188', 'NGC 40', 'NGC 4236', 'NGC 7023', 'IC 342', 'NGC 6543', 'NGC 2403', 'NGC 559', 'Sh2-155', 'NGC 663',
    'NGC 7635', 'NGC 6946', 'NGC 457', 'NGC 869', 'NGC 6826', 'NGC 7243', 'NGC 147', 'NGC 185', 'IC 5146', 'NGC 7000',
    'NGC 4449', 'NGC 7662', 'NGC 891', 'NGC 1275', 'NGC 2419', 'NGC 4244', 'NGC 6888', 'NGC 752', 'NGC 5005', 'NGC 7331',
    'IC 405', 'NGC 4631', 'NGC 6992', 'NGC 6960', 'NGC 4889', 'NGC 4559', 'NGC 6885', 'NGC 4565', 'NGC 2392', 'NGC 3626',
    'Mel 25', 'NGC 7006', 'NGC 7814', 'NGC 7479', 'NGC 5248', 'NGC 2261', 'NGC 6934', 'NGC 2775', 'NGC 2237', 'NGC 2244',
    'IC 1613', 'NGC 4697', 'NGC 3115', 'NGC 2506', 'NGC 7009', 'NGC 246', 'NGC 6822', 'NGC 2360', 'NGC 3242', 'NGC 4038',
    'NGC 4039', 'NGC 247', 'NGC 7293', 'NGC 2362', 'NGC 253', 'NGC 5694', 'NGC 1097', 'NGC 6729', 'NGC 6302', 'NGC 300',
    'NGC 2477', 'NGC 55', 'NGC 1851', 'NGC 3132', 'NGC 6124', 'NGC 6231', 'NGC 5128', 'NGC 6541', 'NGC 3201', 'NGC 5139',
    'NGC 6352', 'NGC 6193', 'NGC 4945', 'NGC 5286', 'IC 2391', 'NGC 6397', 'NGC 1261', 'NGC 5823', 'NGC 6087', 'NGC 2867',
    'NGC 3532', 'NGC 3372', 'NGC 6752', 'NGC 4755', 'NGC 6025', 'NGC 2516', 'NGC 3766', 'NGC 4609', 'Coalsack', 'IC 2944',
    'NGC 6744', 'IC 2602', 'NGC 2070', 'NGC 362', 'NGC 4833', 'NGC 104', 'NGC 6101', 'NGC 4372', 'NGC 3195',
]

# Drawn elsewhere: the Andromeda and Triangulum galaxies with their companions (sky shader), the large nebulae
# (OpenNGC lists M16 as the Eagle Nebula; its cluster is added below), the Coalsack, the Tarantula Nebula and the Sagittarius Star Cloud (baked into the Milky Way), and a double star and an
# asterism that are only stars.
EXCLUDED = {
    'NGC0224', 'NGC0221', 'NGC0205', 'NGC0598',
    'NGC1976', 'NGC1982', 'NGC6523', 'NGC6514', 'NGC6618', 'NGC2237', 'NGC7000', 'NGC3372', 'NGC6992', 'NGC6960',
    'C099', 'NGC2070', 'IC4715', 'M040', 'NGC6994', 'NGC6611',
}

# OpenNGC lists these reflection nebulae only as nebulae.
KIND_OVERRIDES = {'NGC7023': REFLECTION, 'NGC6729': REFLECTION}

# Famous objects whose look depends on a shape OpenNGC does not record, some with their full extent (major and minor
# diameter in arcminutes, position angle in degrees) where OpenNGC gives only the bright core or no orientation.
SHAPES = {
    'NGC4594': (FLAG_DUST_LANE, None),               # the Sombrero's lane crosses a bulge too round for the rule below
    'NGC5128': (FLAG_DUST_LANE, None),               # Centaurus A
    'NGC6720': (FLAG_RING, (1.4, 1.0, 60.0)),        # the Ring Nebula (M57)
    'NGC7293': (FLAG_RING, None),                    # the Helix Nebula
    'NGC6853': (FLAG_HOURGLASS, (8.0, 5.7, 125.0)),  # the Dumbbell Nebula (M27)
    'NGC3587': (FLAG_EYES, (3.4, 3.3, 120.0)),       # the Owl Nebula (M97)
    'NGC0650': (0, (2.7, 1.8, 40.0)),                # the Little Dumbbell (M76), its bright bar
    'NGC6302': (0, (3.0, 0.9, 100.0)),               # the Bug Nebula, its lobes
    'NGC6888': (FLAG_SHELL, (18.0, 12.0, 45.0)),     # the Crescent Nebula
}

# Famous companions that belong with catalogued objects, and the second half of the Double Cluster (C14).
EXTRA = ['NGC5195', 'NGC3628', 'NGC0884']

# Objects OpenNGC does not list as such: the Pleiades' reflection nebulosity, about 1 degree across around Merope at a
# surface brightness near 22.5 mag/arcsec^2, and the open cluster in the Eagle Nebula (M16).
MANUAL = [
    (REFLECTION, 56.75, 24.12, 60.0, 45.0, 0.0, 6.5, 0.0, 0),
    (OPEN_CLUSTER, 274.70, -13.81, 7.0, 7.0, 0.0, 6.0, 0.0, 0),
]


def sexagesimal(text, hours):
    sign = -1.0 if text.strip().startswith('-') else 1.0
    parts = [abs(float(p)) for p in text.strip().lstrip('+-').split(':')]
    value = parts[0] + parts[1] / 60.0 + parts[2] / 3600.0
    return sign * value * (15.0 if hours else 1.0)


def number(text):
    try:
        return float(text)
    except ValueError:
        return None


def bulge_fraction(hubble):
    h = hubble.strip()
    if h.startswith('E'):
        return 1.0
    if h.startswith('S0'):
        return 0.6
    for prefix, fraction in (('SBa', 0.45), ('Sa', 0.45), ('SBb', 0.3), ('Sb', 0.3), ('SBc', 0.15), ('Sc', 0.15)):
        if h.startswith(prefix):
            return fraction
    if h.startswith(('Sd', 'SBd', 'Sm', 'SBm', 'I')):
        return 0.05
    return 0.3


def key_for(designation):
    m = re.match(r'(NGC|IC)\s*(\d+)$', designation)
    if m:
        return '%s%04d' % (m.group(1), int(m.group(2)))
    m = re.match(r'Mel\s*(\d+)$', designation)
    if m:
        return 'Mel%03d' % int(m.group(1))
    m = re.match(r'Sh2-(\d+)$', designation)
    if m:
        return 'C009' if m.group(1) == '155' else None
    return {'Coalsack': 'C099'}.get(designation)


def resolve(rows, name):
    row = rows.get(name)
    # Duplicate entries point at the main one through the NGC or IC column.
    while row is not None and row['Type'] == 'Dup':
        target = None
        if row['NGC']:
            target = 'NGC%04d' % int(row['NGC'].split(',')[0])
        elif row['IC']:
            target = 'IC%04d' % int(row['IC'].split(',')[0])
        row = rows.get(target) if target else None
        name = target
    return name, row


def build_stars(path):
    stars = []
    with open(path, encoding='latin-1') as f:
        for line in f:
            if len(line) < 107 or not line[75:77].strip():
                continue
            vmag = number(line[102:107])
            if vmag is None or vmag > BRIGHT_STAR_LIMIT:
                continue
            ra = (int(line[75:77]) + int(line[77:79]) / 60.0 + float(line[79:83]) / 3600.0) * 15.0
            dec = int(line[84:86]) + int(line[86:88]) / 60.0 + int(line[88:90]) / 3600.0
            if line[83] == '-':
                dec = -dec
            bv = number(line[109:114])
            stars.append((ra, dec, vmag, 0.6 if bv is None else bv))
    return stars


def build_deep_sky(ngc_path, addendum_path):
    rows = {}
    for path in (ngc_path, addendum_path):
        with open(path, newline='', encoding='utf-8') as f:
            for row in csv.DictReader(f, delimiter=';'):
                rows[row['Name']] = row
    names = []
    messier = {int(row['M']): name for name, row in rows.items() if row['M']}
    for m in range(1, 111):
        if m in messier:
            names.append(messier[m])
    # M102 is usually taken to be NGC 5866.
    names.append('NGC5866')
    for designation in CALDWELL:
        key = key_for(designation)
        if key:
            names.append(key)
    names += EXTRA

    objects = []
    seen = set()
    for name in names:
        name, row = resolve(rows, name)
        if row is None or name in seen or name in EXCLUDED:
            continue
        seen.add(name)
        kind = KIND_OVERRIDES.get(name, KINDS.get(row['Type']))
        if kind is None:
            continue
        ra = sexagesimal(row['RA'], True)
        dec = sexagesimal(row['Dec'], False)
        major = number(row['MajAx']) or 1.0
        minor = number(row['MinAx']) or major
        angle = number(row['PosAng']) or 0.0
        vmag = number(row['V-Mag'])
        if vmag is None:
            bmag = number(row['B-Mag'])
            vmag = bmag - 0.7 if bmag is not None else None
        if vmag is None:
            surface = number(row['SurfBr'])
            area = math.pi / 4.0 * major * minor * 3600.0
            vmag = surface - 2.5 * math.log10(area) if surface is not None else 10.0
        bulge = bulge_fraction(row['Hubble']) if kind == GALAXY else 0.0
        flags = 0
        if kind == GALAXY and minor / major < 0.3 and bulge < 1.0:
            flags |= FLAG_DUST_LANE
        shape, extent = SHAPES.get(name, (0, None))
        flags |= shape
        if extent is not None:
            major, minor, angle = extent
        objects.append((kind, ra, dec, major, minor, angle, vmag, bulge, flags))
    return objects + MANUAL


def main():
    bsc, ngc, addendum, out = sys.argv[1:5]
    os.makedirs(out, exist_ok=True)
    stars = build_stars(bsc)
    with open(os.path.join(out, 'bright_stars.bin'), 'wb') as f:
        f.write(struct.pack('>i', len(stars)))
        for star in stars:
            f.write(struct.pack('>ffff', *star))
    objects = build_deep_sky(ngc, addendum)
    with open(os.path.join(out, 'deep_sky.bin'), 'wb') as f:
        f.write(struct.pack('>i', len(objects)))
        for o in objects:
            f.write(struct.pack('>Bfffffffb', *o))
    kinds = {}
    for o in objects:
        kinds[o[0]] = kinds.get(o[0], 0) + 1
    print('%d bright stars, %d deep-sky objects by kind %s' % (len(stars), len(objects), sorted(kinds.items())))


if __name__ == '__main__':
    main()
