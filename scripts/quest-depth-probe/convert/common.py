
"""Arithmetic the exporter and the on-device converter (Quest/depth's DepthModelBuilder.java) must share
exactly: the resized position table and the self-test picture."""
import numpy as np

def interpolate_positions(table, rows, cols):
    """The 37x37 position table resized to rows x cols patches, plus the class position first.
    Bicubic as torch's (a = -0.75, align_corners=False), in float32 with every operation rounded
    on its own, so Java reproduces it bit for bit (a compiled kernel may fuse multiply-adds)."""
    f = np.float32
    a = f(-0.75)
    side = int(round((table.shape[0] - 1) ** 0.5))
    grid = table[1:].reshape(side, side, -1)

    def near(x): return ((a + f(2)) * x - (a + f(3))) * x * x + f(1)
    def far(x): return ((a * x - f(5) * a) * x + f(8) * a) * x - f(4) * a

    def taps(count):
        scale = f(side) / f(count)
        out = []
        for i in range(count):
            at = scale * (f(i) + f(0.5)) - f(0.5)
            base = int(np.floor(at))
            t = at - f(base)
            u = f(1) - t
            indices = [min(max(base + k, 0), side - 1) for k in (-1, 0, 1, 2)]
            out.append((indices, [far(t + f(1)), near(t), near(u), far(u + f(1))]))
        return out

    result = np.empty((rows * cols + 1, table.shape[1]), np.float32)
    result[0] = table[0]
    across = taps(cols)
    for r, (ys, wy) in enumerate(taps(rows)):
        for c, (xs, wx) in enumerate(across):
            total = None
            for y, weight_y in zip(ys, wy):
                line = grid[y, xs[0]] * wx[0]
                for x, weight_x in zip(xs[1:], wx[1:]):
                    line = line + grid[y, x] * weight_x
                total = line * weight_y if total is None else total + line * weight_y
            result[1 + r * cols + c] = total
    return result

def test_image(width, height):
    """A drawn scene (sky, a checked floor in perspective, three boxes), uint8 RGB, integer maths only."""
    y, x = np.mgrid[0:height, 0:width].astype(np.int64)
    horizon = height * 2 // 5
    sky = np.stack([110 + 90 * y // horizon, 150 + 70 * y // horizon, np.full_like(y, 235)], -1)
    depth = np.maximum(y - horizon + 1, 1)
    u = (x - width // 2) * 256 // depth
    v = height * 1024 // depth
    check = ((u // 96) + (v // 160)) % 2
    shade = 128 + 127 * np.minimum(depth, height - horizon) // (height - horizon)
    floor = np.stack([(90 + 90 * check) * shade // 255, (80 + 85 * check) * shade // 255, (70 + 75 * check) * shade // 255], -1)
    image = np.where((y < horizon)[..., None], sky, floor)
    # left, top, right, bottom in hundredths; far to near
    for box, colour in (((62, 28, 72, 52), (120, 130, 150)), ((18, 30, 38, 68), (170, 70, 60)), ((55, 45, 90, 92), (60, 130, 80))):
        left, top, right, bottom = width * box[0] // 100, height * box[1] // 100, width * box[2] // 100, height * box[3] // 100
        side = (right - left) // 5
        front = (x >= left) & (x < right) & (y >= top) & (y < bottom)
        image[front] = colour
        edge = (x >= right) & (x < right + side) & (y >= top - (x - right) // 2) & (y < bottom - (x - right))
        image[edge] = [c * 3 // 5 for c in colour]
    return image.astype(np.uint8)

GOLDEN = 16

def block_means(values, width, height):
    """A map averaged into a 16 x 16 grid: what the self-test compares."""
    values = np.asarray(values, np.float64).reshape(height, width)
    return np.array([values[r * height // GOLDEN:(r + 1) * height // GOLDEN, c * width // GOLDEN:(c + 1) * width // GOLDEN].mean()
                     for r in range(GOLDEN) for c in range(GOLDEN)])
