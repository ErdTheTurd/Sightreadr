import json, sys, difflib, music21 as m
from tokens2events import events
def fixture_events(path):
    s = m.converter.parse(path); ev = []
    for pi, p in enumerate(s.parts):
        for st in ([p] if not hasattr(p,'getElementsByClass') else [p]):
            for n in st.flatten().notesAndRests:
                staff = 1
                if len(s.parts) == 1 and hasattr(n, 'activeSite'): pass
                for q in ([None] if n.isRest else (n.pitches)):
                    staff = 2 if (q is not None and getattr(n, 'staff', None)) else 1
                    ev.append((float(n.offset), q.midi if q is not None else None, float(n.quarterLength), q.nameWithOctave if q is not None else 'rest'))
    return ev
def key(e): return (round(e[0],3), -(e[1] if e[1] is not None else -1))
for name, img in [(a.split(':')[0], a.split(':')[1]) for a in sys.argv[1:]]:
    fx = sorted(fixture_events(f'sr/Sightreadr/Score/Fixtures/{name}.musicxml'), key=key)
    rec = json.load(open(f'lite2-{img}.json'))['systems']
    rv = sorted([(e[0], e[2], e[3], e[4]) for e in events(rec)], key=key)
    A = [(e[1], e[2]) for e in fx]; B = [(e[1], e[2]) for e in rv]
    sm = difflib.SequenceMatcher(a=A, b=B, autojunk=False)
    match = sum(b.size for b in sm.get_matching_blocks())
    print(f'{img}: fixture={len(A)} recognized={len(B)} pitch+rhythm matches={match} ({100*match/len(A):.1f}%)')
    for op,i1,i2,j1,j2 in sm.get_opcodes():
        if op != 'equal': print('   ', op, [x[3] for x in fx[i1:i2]], [x[2] for x in fx[i1:i2]], '->', [x[3] for x in rv[j1:j2]], [x[2] for x in rv[j1:j2]])
