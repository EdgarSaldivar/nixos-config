"""Ask the NVIDIA driver (read only) which physical place (GPC, TPC, SM) each core number has."""
import ctypes as C, fcntl, os, struct
ctl = os.open('/dev/nvidiactl', os.O_RDWR); dev = os.open('/dev/nvidia0', os.O_RDWR)
def io(nr, buf): fcntl.ioctl(ctl, (3 << 30) | (len(buf) << 16) | (ord('F') << 8) | nr, buf); return buf
def alloc(root, parent, new, cls, params=b''):
    p = C.create_string_buffer(params, len(params)) if params else None
    b = io(0x2B, bytearray(struct.pack('<IIIIQQIIII', root, parent, new, cls, C.addressof(p) if p else 0, 0, len(params), 0, 0, 0)))
    r = struct.unpack('<IIIIQQIIII', b); assert r[8] == 0, f'alloc class {cls:#x}: status {r[8]:#x}'; return r[2]
def control(root, obj, cmd, size):
    p = C.create_string_buffer(size); b = io(0x2A, bytearray(struct.pack('<IIIIQII', root, obj, cmd, 0, C.addressof(p), size, 0)))
    s = struct.unpack('<IIIIQII', b)[6]; assert s == 0, f'control {cmd:#x}: status {s:#x}'; return p.raw
root = alloc(0, 0, 0, 0x41); d = alloc(root, root, 0xCA110001, 0x80, struct.pack('<IIIIIIQQQII', 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0)); s = alloc(root, d, 0xCA110002, 0x2080, struct.pack('<I', 0))
raw = control(root, s, 0x2080121B, 512 * 18 + 8 + 16); n, t = struct.unpack_from('<HH', raw, 512 * 18); print('cores', n, 'pairs', t)
rows = [(i,) + struct.unpack_from('<9H', raw, i * 18) for i in range(n)]
for g in sorted({r[1] for r in rows}): print(f'GPC {g}:', ' '.join(f'T{r[2]}S{r[3]}=#{r[0]}(g{r[4]},v{r[9]})' for r in sorted((r for r in rows if r[1] == g), key=lambda r: (r[2], r[3]))))
