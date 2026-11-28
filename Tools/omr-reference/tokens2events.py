"""Convert homr symbols (per system) into note events: (onset_quarters, staff, midi, dur_quarters, name)."""
import re
STEP = {'C':0,'D':2,'E':4,'F':5,'G':7,'A':9,'B':11}
SHARPS = ['F','C','G','D','A','E','B']; FLATS = ['B','E','A','D','G','C','F']
def dur(r):
    m = re.match(r'(note|rest)_(\d+)(\.*)', r)
    if not m: return None
    base = 4.0 / int(m.group(2)); d = base; add = base
    for _ in m.group(3): add /= 2; d += add
    return d
def events(systems):
    ev = []; t = 0.0; key = 0
    for sysm in systems:
        acc = {}  # (staff, step+oct) -> alter for current measure
        groups = []; in_chord = False
        for s in sysm['symbols']:
            r = s['rhythm']
            if r.startswith('keySignature_'): key = int(r.split('_')[1]); continue
            if r == 'barline': groups.append('bar'); continue
            if r == 'chord': in_chord = True; continue
            if r.startswith(('note', 'rest')):
                if in_chord and groups and groups[-1] != 'bar': groups[-1].append(s)
                else: groups.append([s])
                in_chord = False
        for g in groups:
            if g == 'bar': acc = {}; continue
            step_ds = []
            for s in g:
                d = dur(s['rhythm']); staff = 2 if s['position'] == 'lower' else 1
                step_ds.append(d)
                if s['rhythm'].startswith('rest'): ev.append((t, staff, None, d, 'rest')); continue
                p = s['pitch']; letter, octv = p[0], int(p[1:])
                lift = s['lift']; k = (staff, p)
                if lift in ('#','##','b','bb','N'):
                    alter = {'#':1,'##':2,'b':-1,'bb':-2,'N':0}[lift]; acc[k] = alter
                elif k in acc: alter = acc[k]
                else:
                    alter = 1 if (key > 0 and letter in SHARPS[:key]) else (-1 if (key < 0 and letter in FLATS[:-key]) else 0)
                midi = 12*(octv+1) + STEP[letter] + alter
                name = letter + {1:'#',2:'##',-1:'-',-2:'--',0:''}[alter] + str(octv)
                ev.append((t, staff, midi, d, name))
            t += min(step_ds)
    return ev
