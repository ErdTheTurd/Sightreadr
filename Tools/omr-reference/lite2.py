"""homr-lite v2 reference: strip-based staff detection, per-staff straightening, homr transformer."""
import sys, os, json, numpy as np
from PIL import Image, ImageOps, ImageFilter

def binarize(gray, r=15, c=20):
    blur = np.array(Image.fromarray(gray).filter(ImageFilter.BoxBlur(r))).astype(int)
    return (gray.astype(int) < blur - c).astype(np.uint8)

def deskew(gray):
    sc = min(1.0, 800 / max(gray.shape)); small = Image.fromarray(gray)
    if sc < 1: small = small.resize((int(gray.shape[1]*sc), int(gray.shape[0]*sc)))
    best = (0.0, -1.0)
    for a in np.arange(-8, 8.01, 0.25):
        r = np.array(small.rotate(a, resample=Image.BILINEAR, fillcolor=255))
        p = binarize(r).sum(axis=1).astype(float); s = float((p**2).sum())
        if s > best[1]: best = (float(a), s)
    return np.array(Image.fromarray(gray).rotate(best[0], resample=Image.BILINEAR, fillcolor=255)), best[0]

def staves_in_strip(ink_strip):
    row = ink_strip.mean(axis=1)
    if row.max() <= 0: return []
    peaks = [y for y in range(1, len(row)-1) if row[y] >= 0.45 and row[y] >= row[y-1] and row[y] >= row[y+1]]
    lines = []
    for y in peaks:
        if lines and y - lines[-1][-1] <= 2: lines[-1].append(y)
        else: lines.append([y])
    ys = [float(np.mean(l)) for l in lines]
    out = []; i = 0
    while i + 4 < len(ys):
        g = ys[i:i+5]; d = np.diff(g)
        if d.max() < 1.35 * d.min() and d.min() > 3: out.append(g); i += 5
        else: i += 1
    return out

def find_staves(gray, strips=16):
    h, w = gray.shape; ink = binarize(gray)
    sw = w // strips; dets = []
    for k in range(strips):
        x0 = k * sw
        for g in staves_in_strip(ink[:, x0:x0+sw]):
            dets.append(dict(x=x0 + sw/2, center=g[2], top=g[0], bottom=g[4], unit=float(np.mean(np.diff(g)))))
    dets.sort(key=lambda d: d['center'])
    # cluster detections into staves (centers within 2 units after slope tolerance)
    staves = []
    for d in sorted(dets, key=lambda d: d['x']):
        best = None
        for s in staves:
            last = s[-1]
            if abs(d['center'] - last['center']) < 2.0 * d['unit'] and d['x'] > last['x']: 
                if best is None or abs(d['center']-last['center']) < abs(d['center']-best[-1]['center']): best = s
        if best is not None: best.append(d)
        else: staves.append([d])
    out = []
    for s in staves:
        if len(s) < 2: continue
        xs = np.array([d['x'] for d in s]); cs = np.array([d['center'] for d in s])
        slope, icpt = np.polyfit(xs, cs, 1) if len(s) > 1 else (0.0, cs[0])
        unit = float(np.median([d['unit'] for d in s]))
        # horizontal extent: from the strip detections, walk left/right while >=3 of 5 lines have ink
        def present(x):
            if x < 0 or x >= w: return False
            c = slope*x + icpt; hits = 0
            for k in (-2, -1, 0, 1, 2):
                y = int(round(c + k*unit)); 
                if 1 <= y < h-2 and ink[y-2:y+3, x].any(): hits += 1
            return hits >= 4
        xs_sorted = sorted(d['x'] for d in s)
        x0 = int(xs_sorted[0]); x1 = int(xs_sorted[-1]); miss = 0; x = x0
        while x > 0:
            x -= 1
            if present(x): x0 = x; miss = 0
            else:
                miss += 1
                if miss > 1.5*unit: break
        miss = 0; x = x1
        while x < w-1:
            x += 1
            if present(x): x1 = x; miss = 0
            else:
                miss += 1
                if miss > 1.5*unit: break
        if x1 - x0 < 8*unit: continue
        out.append(dict(slope=float(slope), icpt=float(icpt), unit=unit, x0=int(x0), x1=int(x1)))
    out.sort(key=lambda s: s['icpt'] + s['slope']*(s['x0']+s['x1'])/2)
    return out, ink

def center_y(s, x): return s['slope']*x + s['icpt']

def group_systems(staves, ink):
    systems = []; i = 0
    while i < len(staves):
        s = staves[i]
        if i + 1 < len(staves):
            t = staves[i+1]; xl = min(s['x0'], t['x0']); u = s['unit']
            found = False
            for x in range(max(0, int(xl - 3*u)), int(xl + 2*u)):
                y0 = int(center_y(s, x) + 2*u); y1 = int(center_y(t, x) - 2*u)
                if y1 > y0 and ink[y0:y1, max(0,x-1):x+2].max(axis=1).mean() > 0.9: found = True; break
            if found and center_y(t, xl) - center_y(s, xl) < 14*u:
                systems.append([s, t]); i += 2; continue
        systems.append([s]); i += 1
    return systems

def straighten_crop(gray, system, y_above, y_below):
    """Crop the system along its slope (shear), pad 2 units L/R, 4 units T/B."""
    u = np.mean([s['unit'] for s in system]); slope = np.mean([s['slope'] for s in system])
    x0 = max(0, int(min(s['x0'] for s in system) - 2*u)); x1 = min(gray.shape[1], int(max(s['x1'] for s in system) + 2*u))
    top_off = -2*u - 4*u; bot_off = 2*u + 4*u
    first, last = system[0], system[-1]
    rows_top = [center_y(first, x) + top_off for x in range(x0, x1)]
    H = int(round((center_y(last, x0) - center_y(first, x0)) + bot_off - top_off))
    out = np.full((H, x1 - x0), 255, np.uint8)
    for j, x in enumerate(range(x0, x1)):
        yt = rows_top[j]
        lo = max(yt, y_above(x)); hi = min(yt + H, y_below(x))
        ys = np.arange(int(np.ceil(lo)), int(hi))
        ys = ys[(ys >= 0) & (ys < gray.shape[0])]
        out[(ys - int(round(yt))).clip(0, H-1), j] = gray[ys, x]
    return out

def to_canvas(crop):
    H, W = 256, 1280; h, w = crop.shape
    if h / w > H / W: nw, nh = int(w / h * H), H
    else: nw, nh = W, int(h / w * W)
    r = np.array(Image.fromarray(crop).resize((nw, nh), Image.BILINEAR))
    canvas = np.full((H, W), 255, np.uint8); yo = (H - nh) // 2
    canvas[yo:yo+nh, :nw] = r
    return canvas

_model = None
def model():
    global _model
    if _model is None:
        from homr.transformer.staff2score import Staff2Score
        from homr.transformer.configs import Config
        cfg = Config(); cfg.use_gpu_inference = False
        if os.environ.get("ENC"): cfg.filepaths.encoder_path = os.environ["ENC"]
        _model = Staff2Score(cfg)
    return _model

def read(path):
    from homr.transformer.vocabulary import is_upper_or_has_no_position
    gray = np.array(ImageOps.exif_transpose(Image.open(path)).convert('L'))
    gray, angle = deskew(gray)
    staves, ink = find_staves(gray)
    systems = group_systems(staves, ink)
    res = []
    for k, sysm in enumerate(systems):
        prev = systems[k-1][-1] if k else None; nxt = systems[k+1][0] if k+1 < len(systems) else None
        ya = (lambda x: (center_y(prev, x) + center_y(sysm[0], x)) / 2) if prev else (lambda x: 0)
        yb = (lambda x: (center_y(sysm[-1], x) + center_y(nxt, x)) / 2) if nxt else (lambda x: gray.shape[0])
        canvas = to_canvas(straighten_crop(gray, sysm, ya, yb))
        Image.fromarray(canvas).save(path + f'.sys{k}.png')
        syms = model().predict(canvas)
        if len(sysm) == 1: syms = [s for s in syms if is_upper_or_has_no_position(s.position)]
        res.append(dict(staves=len(sysm), symbols=[dict(rhythm=s.rhythm, pitch=s.pitch, lift=s.lift, position=s.position) for s in syms]))
    return dict(angle=angle, staves=len(staves), systems=res)

if __name__ == '__main__':
    print(json.dumps(read(sys.argv[1])))
