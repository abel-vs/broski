#!/usr/bin/env python3
"""Sculpt the Broski figures, Adam and Eve, in the coordinate system of Head.usdz.

Run with Python 3, numpy, scipy, scikit-image, and Apple's usdcat / usdzip:
    python3 scripts/make-body.py
Adam is marched from his field. Eve is a morph target on Adam's mesh (same vertices in the
same order), so the app can blend between the two shapes.
The field joins transverse anatomical sections into one continuous skin. Each
section describes the right side; bilateral structures mirror across x = 0.
"""
from pathlib import Path
from tempfile import TemporaryDirectory
import subprocess
import sys

import numpy as np
from scipy.interpolate import CubicSpline, PchipInterpolator, RegularGridInterpolator
from scipy.ndimage import gaussian_filter1d
from skimage.measure import marching_cubes


ROOT = Path(__file__).resolve().parents[1]
RESOURCES = ROOT / "Packages/BroskiPersona/Sources/BroskiPersona/Resources"
STEP = 0.021   # fine enough for the hands and feet


def profile(stations, interpolator=PchipInterpolator):
    """Interpolate x center, z center, half-width and half-depth by elevation."""
    rows = np.array(sorted(stations), dtype=float)
    return interpolator(rows[:, 0], rows[:, 1:], extrapolate=False)


# Sagittal depth follows the natural lumbar curve. Negative z is the back.
adam_trunk = profile([
    (-4.05, 0, -.02, .12, .16), (-3.90, 0, -.04, .53, .37),
    (-3.66, 0, -.04, .72, .43), (-3.41, 0, -.035, .78, .43),
    (-3.14, 0, -.018, .765, .411), (-2.85, 0, -.025, .72, .400),
    (-2.54, 0, -.043, .746, .426), (-2.20, 0, -.06, .833, .481),
    (-1.91, 0, -.077, .909, .519), (-1.57, 0, -.083, .935, .513),
    (-1.32, 0, -.08, .885, .442), (-1.16, 0, -.08, .78, .357),
    (-1.02, 0, -.07, .60, .29), (-.90, 0, -.065, .41, .26),
    (-.78, 0, -.065, .29, .25), (-.56, 0, -.068, .26, .255),
    (-.44, 0, -.072, .248, .262), (-.34, 0, -.078, .238, .268),
    # Above the jaw line the neck continues up inside the skull, and its back leans and
    # deepens into the occiput so the nape meets the head in one curve, not a ledge.
    (-.22, 0, -.098, .226, .276), (-.10, 0, -.12, .20, .27), (.02, 0, -.13, .16, .22),
])

# Shoulder cap, upper arm, elbow, forearm and wrist share one longitudinal
# envelope. The radius peaks higher on the upper arm than on the forearm.
adam_arm = profile([
    (-3.990, 1.77, .09, .030, .026), (-3.94, 1.762, .085, .085, .070), (-3.87, 1.75, .08, .125, .103), (-3.70, 1.70, .055, .144, .131),
    (-3.47, 1.64, .018, .174, .164), (-3.24, 1.55, -.027, .219, .211),
    (-3.00, 1.48, -.067, .225, .221), (-2.80, 1.45, -.085, .214, .212),
    (-2.60, 1.396, -.087, .210, .221), (-2.38, 1.339, -.086, .226, .245),
    (-2.10, 1.275, -.085, .248, .262), (-1.81, 1.218, -.075, .263, .276),
    (-1.57, 1.148, -.071, .281, .295), (-1.38, 1.087, -.072, .281, .289),
    (-1.21, 1.042, -.074, .221, .249), (-1.115, 1.023, -.075, .060, .087),
])

adam_leg = profile([
    (-8.26, .47, -.082, .084, .079), (-8.08, .47, -.102, .145, .135),
    (-7.92, .47, -.123, .159, .149), (-7.76, .472, -.122, .154, .162),
    (-7.49, .476, -.108, .171, .180), (-7.19, .488, -.106, .208, .211),
    (-6.91, .504, -.126, .270, .267), (-6.66, .515, -.136, .291, .295),
    (-6.46, .504, -.115, .277, .264), (-6.23, .481, -.076, .232, .211),
    (-6.06, .482, -.046, .224, .215), (-5.88, .480, -.024, .242, .232),
    (-5.73, .471, -.027, .248, .244), (-5.48, .457, -.049, .285, .280),
    (-5.26, .459, -.059, .325, .338), (-4.95, .475, -.078, .376, .378),
    (-4.57, .481, -.095, .405, .393), (-4.18, .463, -.102, .426, .417),
    (-3.88, .445, -.114, .403, .399), (-3.64, .410, -.116, .370, .356),
    (-3.43, .385, -.100, .319, .304), (-3.23, .362, -.082, .245, .236),
    (-3.02, .346, -.066, .128, .142),
], CubicSpline)


# Eve: sculpted at Adam's scale, then scaled to 94% below the neck (see body_field), so she
# is shorter with a relatively larger head. Shoulders about as wide as the hips, a defined
# waist (about 0.7 of hip width), fuller hips and thighs with a stronger lumbar curve, a
# slimmer neck, and arms and legs with softer relief. Smooth like the head: no detail.
eve_trunk = profile([
    (-4.05, 0, -.03, .14, .17), (-3.90, 0, -.05, .60, .39),
    (-3.66, 0, -.055, .815, .45), (-3.41, 0, -.05, .845, .44),
    (-3.14, 0, -.03, .775, .40), (-2.88, 0, -.025, .655, .355),
    (-2.70, 0, -.03, .610, .345), (-2.52, 0, -.04, .625, .36),
    (-2.20, 0, -.055, .695, .40), (-1.91, 0, -.07, .760, .43),
    (-1.57, 0, -.077, .795, .43), (-1.32, 0, -.075, .765, .39),
    (-1.16, 0, -.075, .675, .32), (-1.02, 0, -.068, .530, .27),
    (-.90, 0, -.064, .365, .24), (-.78, 0, -.064, .250, .225),
    (-.56, 0, -.066, .226, .228), (-.44, 0, -.070, .216, .236),
    (-.34, 0, -.076, .208, .244), (-.22, 0, -.095, .198, .252),
    (-.10, 0, -.115, .178, .246), (.02, 0, -.125, .145, .20),
])


def eve_relief(x, y):
    # Smooth like the head: a modest, softly blended bust and a rounder seat below the
    # lumbar curve; no other surface detail.
    lateral = np.hypot(x, .12)
    bust = .088 * bell(lateral, y - .06*lateral, .28, -1.88, .27, .26)
    rear = .024 * bell(lateral, y, .38, -1.85, .38, .55)
    rear += .115 * bell(lateral, y, .32, -3.56, .33, .40)
    return bust, rear

def reshaped(shape, width, dx=lambda y: 0, interpolator=PchipInterpolator):
    """A profile derived from another: half-width and half-depth scaled by width(y), and the
    centre moved sideways by dx(y)."""
    rows = np.column_stack([shape.x, shape(shape.x)])
    k = np.array([width(y) for y in rows[:, 0]])
    rows[:, 1] += [dx(y) for y in rows[:, 0]]
    rows[:, 3] *= k
    rows[:, 4] *= k
    return profile(rows.tolist(), interpolator)


def window(y, a, b, soft=.25):
    """1 between elevations a and b (a < b), easing off over `soft`."""
    return np.clip((y - a + soft) / soft, 0, 1) * np.clip((b + soft - y) / soft, 0, 1)


# Slimmer arms, a lighter deltoid cap.
eve_arm = reshaped(adam_arm, lambda y: .84 - .04 * window(y, -1.5, -1.1, .2))
# Fuller thighs and hips, slimmer knees, calves and ankles; knees drawn slightly inward.
eve_leg = reshaped(
    adam_leg,
    lambda y: 1 + .07 * window(y, -4.7, -3.4, .35) - .08 * window(y, -6.0, -5.35, .3)
              - .12 * window(y, -8.3, -6.2, .3),
    dx=lambda y: -.035 * window(y, -6.1, -5.3, .45),
    interpolator=CubicSpline,
)



def softened(shape, sigma, ends=.18):
    """Resample a profile and blur it along its length, so the outline flows like the head's
    instead of following knees, elbows and muscle bellies. Sigma is in model units. The
    tapered ends (wrist, ankle, neck, crotch) are kept as authored."""
    ys = np.arange(shape.x[0], shape.x[-1], .01)
    rows = shape(ys)
    blurred = gaussian_filter1d(rows, sigma / .01, axis=0, mode="nearest")
    keep = np.clip(np.minimum(ys - ys[0], ys[-1] - ys) / ends, 0, 1)[:, None]
    rows = rows + (blurred - rows) * keep
    return PchipInterpolator(ys, rows, extrapolate=False)


def smooth_join(a, b, radius):
    overlap = np.maximum(radius - np.abs(a - b), 0)
    return np.minimum(a, b) - overlap * overlap / (4 * radius)


def bell(x, y, center_x, center_y, width, height):
    return np.exp(-((x - center_x) / width)**2 - ((y - center_y) / height)**2)


def section(x, y, z, shape, relief=0, rear=0):
    if not shape.x[0] <= y <= shape.x[-1]:
        return np.full(np.broadcast_shapes(x.shape, z.shape), 3.0)
    cx, cz, width, depth = shape(y)
    # Relief displaces the front/back walls without widening the silhouette.
    wall = np.where(z > cz, depth + relief, depth + rear)
    return (np.hypot((x - cx) / width, (z - cz) / wall) - 1) * min(width, depth)


def adam_relief(x, y):
    # Smooth like the head: no muscle detail, only the broad forms of a strong build.
    # A full upper chest above the sternum line, broad lats behind, a compact seat.
    lateral = np.hypot(x, .12)
    chest = .068 * bell(lateral, y - .09*lateral, .36, -1.72, .55, .50)
    rear = .045 * bell(lateral, y, .43, -1.87, .42, .65)
    rear += .046 * bell(lateral, y, .31, -3.66, .36, .44)
    return chest, rear

def torso_field(x, y, z):
    front, rear = F["relief"](x, y)
    return section(x, y, z, F["trunk"], front, rear)


def capsule(x, y, z, start, end, radius):
    p = np.array(start)
    axis = np.subtract(end, p)
    along = np.clip(((x-p[0])*axis[0] + (y-p[1])*axis[1] + (z-p[2])*axis[2]) /
                    np.dot(axis, axis), 0, 1)
    return np.sqrt((x-p[0]-along*axis[0])**2 + (y-p[1]-along*axis[1])**2
                   + (z-p[2]-along*axis[2])**2) - radius


def ellipsoid(x, y, z, center, axes):
    return (np.sqrt(((x-center[0])/axes[0])**2 + ((y-center[1])/axes[1])**2
                    + ((z-center[2])/axes[2])**2) - 1) * min(axes)


def round_box(u, a, t, center, half, r):
    qu = np.abs(u - center[0]) - half[0] + r
    qa = np.abs(a - center[1]) - half[1] + r
    qt = np.abs(t - center[2]) - half[2] + r
    outside = np.sqrt(np.maximum(qu, 0)**2 + np.maximum(qa, 0)**2 + np.maximum(qt, 0)**2)
    return outside + np.minimum(np.maximum(qu, np.maximum(qa, qt)), 0) - r


def segment(u, a, t, p, q, r0, r1):
    """Tapered capsule in hand- or foot-local coordinates."""
    d = np.subtract(q, p)
    h = np.clip(((u-p[0])*d[0] + (a-p[1])*d[1] + (t-p[2])*d[2]) / np.dot(d, d), 0, 1)
    dist = np.sqrt((u-p[0]-h*d[0])**2 + (a-p[1]-h*d[1])**2 + (t-p[2]-h*d[2])**2)
    return dist - (r0 + (r1 - r0) * h)


# Hand frame: hangs from the wrist with the palm toward the thigh, turned a little back, so
# the back of the hand faces out and slightly forward (the relaxed standing position).
WRIST = np.array([1.775, -3.89, .095])
DOWN = np.array([.16, -1, 0]) / np.hypot(.16, 1)
_back = np.array([np.cos(np.radians(28)), 0, np.sin(np.radians(28))])
BACK = _back - DOWN * np.dot(_back, DOWN)
BACK /= np.linalg.norm(BACK)
ACROSS = np.cross(DOWN, BACK)        # little finger (-) to index and thumb (+)

# The finger mass of the mitten follows the middle finger's relaxed curl:
# (length, curl in degrees, half-width across, half-thickness) per segment.
MITTEN = [(.240, 12, .172, .060), (.122, 26, .164, .053), (.060, 16, .156, .048)]


def flat_segment(u, a, t, p, heading, length, half_a, half_t, round_end=False):
    """Distance to a slab segment in the u-t plane with a stadium cross-section (flat faces,
    fully rounded edges). With round_end, the width narrows on a circular arc toward the end,
    so the tip is rounded in the plane of the palm."""
    d = np.array([np.cos(heading), -np.sin(heading)])          # (u, t) direction
    pu, pt = u - p[0], t - p[2]
    h = np.clip(pu*d[0] + pt*d[1], 0, length)
    nu, nt = pu - h*d[0], pt - h*d[1]
    slab = np.hypot(np.maximum(np.abs(a - p[1]) - (half_a - half_t), 0), np.hypot(nu, nt)) - half_t
    if not round_end:
        return slab
    # A flat rounded disc at the end gives the tip a semicircular outline, like a mitten.
    eu, et = p[0] + length*d[0], p[2] + length*d[1]
    along = (u - eu)*d[0] + (t - et)*d[1]
    across_plane = np.hypot(a - p[1], along) - (half_a - half_t)
    normal = -(u - eu)*d[1] + (t - et)*d[0]
    disc = np.hypot(np.maximum(across_plane, 0), normal) - half_t
    return np.minimum(slab, disc)


def hand_field(x, y, z):
    # A mitten, smooth like the head: the palm and its thumb pad, one curled mass for the
    # fingers ending in a rounded tip, and a thumb lobe resting in front of it. About a tenth
    # of standing height, palm and fingers near equal in length.
    px, py, pz = x - WRIST[0], y - WRIST[1], z - WRIST[2]
    u = px*DOWN[0] + py*DOWN[1] + pz*DOWN[2]
    a = px*ACROSS[0] + py*ACROSS[1] + pz*ACROSS[2]
    t = px*BACK[0] + py*BACK[1] + pz*BACK[2]
    palm = round_box(u, a, t, (.235, .0, -.006), (.235, .175, .066), .062)
    # Narrow the heel of the hand into the wrist.
    palm += .040 * np.clip(1 - u / .22, 0, 1) * np.clip(np.abs(a) / .17, 0, 1)
    thenar = ellipsoid(u, a, t, (.20, .135, -.040), (.16, .085, .068))
    palm = smooth_join(palm, thenar, .07)
    p, heading = np.array([.40, .008, -.012]), 0.0
    fingers = np.full(np.broadcast_shapes(u.shape, a.shape), 3.0)
    for i, (length, curl, half_a, half_t) in enumerate(MITTEN):
        heading += np.radians(curl)
        last = i == len(MITTEN) - 1
        segment_field = flat_segment(u, a, t, p, heading, length, half_a, half_t, round_end=last)
        fingers = smooth_join(fingers, segment_field, .04)
        p = p + length * np.array([np.cos(heading), 0, -np.sin(heading)])
    hand = smooth_join(palm, fingers, .06)
    # Thumb lobe: from the thenar pad down and forward, in front of the index side.
    thumb = segment(u, a, t, (.10, .15, -.02), (.29, .222, -.08), .058, .050)
    thumb = smooth_join(thumb, segment(u, a, t, (.29, .222, -.08), (.455, .218, -.118), .050, .040), .03)
    return smooth_join(hand, thumb, .05)


# Foot cross-sections from heel to toe tip, in foot-local axes:
# (forward, lateral centre, half-width, top of the dorsum, bottom of the section).
# Like the head, the foot is one smooth form without separate toes, like a sock: the dorsum
# falls from the ankle to a low, rounded toe box, the heel is narrow, the forefoot widest
# across the ball, and the tip swings toward the big-toe side so the toe line runs obliquely.
foot_sections = profile([
    (-.300, 0, .040, -8.215, -8.290), (-.255, 0, .105, -8.120, -8.335),
    (-.150, 0, .138, -8.055, -8.340), (-.020, -.006, .145, -8.000, -8.340),
    (.120, -.006, .160, -8.040, -8.340), (.280, -.002, .188, -8.095, -8.340),
    (.440, .000, .218, -8.148, -8.340), (.580, -.004, .234, -8.180, -8.340),
    (.700, -.012, .232, -8.200, -8.340), (.800, -.024, .226, -8.208, -8.340),
    (.880, -.040, .208, -8.214, -8.340), (.935, -.056, .172, -8.224, -8.339),
    (.970, -.068, .118, -8.240, -8.337), (.992, -.075, .060, -8.264, -8.334),
    (1.003, -.078, .022, -8.292, -8.332),
])


def foot_field(x, y, z):
    # Foot-local axes for a relaxed, 19-degree toe-out stance.
    dx, dz = x - .47, z + .095
    lateral = .945*dx - .327*dz
    forward = .327*dx + .945*dz
    f = np.clip(forward, foot_sections.x[0], foot_sections.x[-1])
    cl, hw, top, bottom = np.moveaxis(foot_sections(f), -1, 0)
    # Rounded-rectangle cross-section: flat sole, softly rounded dorsum and edges.
    hh = (top - bottom) / 2
    r = np.minimum(hw, hh) * .92
    qa = np.abs(lateral - cl) - hw + r
    qy = np.abs(y - (top + bottom) / 2) - hh + r
    sect = np.hypot(np.maximum(qa, 0), np.maximum(qy, 0)) + np.minimum(np.maximum(qa, qy), 0) - r
    ends = np.maximum(foot_sections.x[0] - forward, forward - foot_sections.x[-1])
    foot = np.maximum(sect, ends)
    # Flat sole, with the medial longitudinal arch lifted under the instep.
    arch = .050 * np.exp(-((lateral + .12)/.10)**2 - ((forward - .22)/.20)**2)
    return np.maximum(foot, -8.34 + arch - y)


def arm_inset(y):
    """How far the arm envelope is pulled toward the body: sets the deltoid span and lets
    the arms hang closer to vertical (relaxed, not an A-pose)."""
    return inset_for(F, y)


def inset_for(fig, y):
    top, wrist = fig["arm_inset"]
    # Optional extra pull at the upper arm, so it rests against the side of the chest.
    extra = fig.get("upper_arm_inset", 0) * window(y, -2.45, -1.75, .35)
    return top + (wrist - top) * np.clip((-1.1 - y) / 2.9, 0, 1) + extra


def scaled(field, center, k, x, y, z):
    """Evaluate a field scaled by k about center (keeps it a distance field)."""
    return field(center[0] + (x - center[0]) / k, center[1] + (y - center[1]) / k,
                 center[2] + (z - center[2]) / k) * k


def smoothstep(a, b, v):
    t = np.clip((v - a) / (b - a), 0, 1)
    return t * t * (3 - 2 * t)


def figure_field(x, y, z):
    field = torso_field(x, y, z)
    arm, leg = F["arm"], F["leg"]
    xa = x + arm_inset(y)
    if arm.x[0] <= y <= arm.x[-1]:
        # A broad, soft blend where the shoulder meets the trapezius, tighter lower down so
        # the arm still leaves the side of the chest.
        radius = .09 + .21 * smoothstep(-1.85, -1.22, y)
        field = smooth_join(field, section(xa, y, z, arm), radius)
    if -4.90 < y < -3.47:
        field = smooth_join(field, scaled(hand_field, WRIST, F["hand"], xa, y, z), .12)
    if leg.x[0] <= y <= leg.x[-1]:
        # A moderate blend: wider ones puff the lower torso out and reveal where the leg
        # begins inside the pelvis as a line around the hips.
        field = smooth_join(field, section(x, y, z, leg), .18)
    if y < -7.68:
        field = smooth_join(field, scaled(foot_field, (.47, -8.34, -.095), F["foot"], x, y, z), .16)
    return field


FIGURES = {
    "Adam": dict(trunk=softened(adam_trunk, .10), arm=softened(adam_arm, .20),
                 leg=softened(adam_leg, .22), relief=adam_relief,
                 arm_inset=(.17, .30), hand=1.0, foot=1.0, height=1.0),
    "Eve": dict(trunk=softened(eve_trunk, .10), arm=softened(eve_arm, .20),
                leg=softened(eve_leg, .22), relief=eve_relief,
                arm_inset=(.23, .40), upper_arm_inset=.12, hand=.90, foot=.88, height=.94),
}
F = FIGURES["Adam"]

NECK = (0, -.40, 0)


def body_field(x, y, z):
    # Scale everything below the head about the neck, so a figure can be shorter (and so
    # relatively larger-headed) while the neck still meets the same head.
    k = F["height"]
    if k == 1:
        return figure_field(x, y, z)
    return figure_field(x / k, NECK[1] + (y - NECK[1]) / k, z / k) * k


def usd_array(rows, item_format):
    return ", ".join(item_format % tuple(row) for row in rows)


XS = np.arange(-2.24, 2.24 + STEP/2, STEP)
YS = np.arange(-8.46, .12, STEP)
ZS = np.arange(-.80, 1.06, STEP)


def sample(name):
    """The figure's field on the grid (bounds in model units, so STEP can change freely)."""
    global F
    F = FIGURES[name]
    x, z = np.abs(XS[:, None]), ZS[None, :]
    # Evaluate transverse planes to avoid several full-volume intermediates.
    return np.stack([body_field(x, y, z) for y in YS], axis=1).astype(np.float32)


def vertex_normals(vertices, faces):
    triangles = vertices[faces]
    face_normals = np.cross(triangles[:,1]-triangles[:,0], triangles[:,2]-triangles[:,0])
    normals = np.zeros_like(vertices)
    for corner in faces.T:
        np.add.at(normals, corner, face_normals)
    return normals / np.maximum(np.linalg.norm(normals, axis=1, keepdims=True), 1e-10)


def march(volume):
    vertices, faces, _, _ = marching_cubes(volume, level=0, spacing=(STEP,)*3,
                                           allow_degenerate=False)
    vertices += (XS[0], YS[0], ZS[0])
    triangles = vertices[faces]
    face_normals = np.cross(triangles[:,1]-triangles[:,0], triangles[:,2]-triangles[:,0])
    if np.sum(triangles[:,0] * face_normals) < 0:
        faces = faces[:, ::-1]
    return vertices, faces


def section_points(x, y, z, shape):
    """section() for arbitrary points (y per point); far outside the profile's range."""
    rows = shape(np.clip(y, shape.x[0], shape.x[-1]))
    cx, cz, width, depth = rows.T
    d = (np.hypot((x - cx) / width, (z - cz) / depth) - 1) * np.minimum(width, depth)
    return np.where((y < shape.x[0]) | (y > shape.x[-1]), 3.0, d)


def morph_target(vertices, source, target, volume):
    """Carry each vertex of the source figure onto the target figure's surface, keeping
    the source topology, so the app can blend the two shapes vertex for vertex.

    Each vertex first follows its own body part, weighted softly at the joins: torso, arm
    and leg cross-sections are rescaled from one figure's profile to the other's at that
    height, the arms follow the change in placement, and hands and feet their change in
    size; then the height below the neck. A few Newton steps on the target's sampled field
    then settle the vertex on the surface (small corrections only, so nothing jumps to a
    neighbouring part)."""
    a, b = FIGURES[source], FIGURES[target]
    x, y, z = vertices.T
    side, ax = np.sign(x) + (x == 0), np.abs(x)

    inset = inset_for

    def rows(shape, yy):
        return shape(np.clip(yy, shape.x[0], shape.x[-1])).T

    def remap(shape_a, shape_b, px, yy, pz):
        """Move a point from one cross-section to the matching place in the other."""
        cxa, cza, wa, da = rows(shape_a, yy)
        cxb, czb, wb, db = rows(shape_b, yy)
        return cxb + (px - cxa) * wb / wa, czb + (pz - cza) * db / da

    # Soft part weights. The arm profile stops at the wrist and the leg profile above the
    # floor, so the hand (beside the thigh, beyond it) and the foot are tagged by region.
    sigmoid = lambda v: 1 / (1 + np.exp(np.clip(v / .08, -50, 50)))
    xa = ax + inset(a, y)
    torso_d = section_points(ax, y, z, a["trunk"])
    hand_region = smoothstep(1.0, 1.15, ax) * smoothstep(-3.55, -3.75, y)
    in_arm = (y >= a["arm"].x[0]) & (y <= a["arm"].x[-1])
    arm_w = np.maximum(sigmoid(section_points(xa, y, z, a["arm"]) - torso_d) * in_arm, hand_region)
    leg_w = np.maximum(sigmoid(section_points(ax, y, z, a["leg"]) - torso_d),
                       smoothstep(-4.3, -4.6, y))
    leg_w *= 1 - arm_w
    torso_w = 1 - arm_w - leg_w

    # Torso.
    tx, tz = remap(a["trunk"], b["trunk"], ax, y, z)
    # Arm, then hand scaled about the wrist (both in arm coordinates, before the inset).
    rx, rz = remap(a["arm"], b["arm"], xa, y, z)
    k = b["hand"] / a["hand"]
    hand_w = smoothstep(-3.62, -3.95, y)
    hx = WRIST[0] + (xa - WRIST[0]) * k
    hy = WRIST[1] + (y - WRIST[1]) * k
    hz = WRIST[2] + (z - WRIST[2]) * k
    arm_y = y + (hy - y) * hand_w
    arm_x = rx + (hx - rx) * hand_w - inset(b, arm_y)
    arm_z = rz + (hz - rz) * hand_w
    # Leg, then foot scaled about the middle of the foot.
    lx, lz = remap(a["leg"], b["leg"], ax, y, z)
    k = b["foot"] / a["foot"]
    foot_w = smoothstep(-7.70, -8.00, y)
    fc = np.array([.47, -8.34, -.095])
    leg_x = lx + (fc[0] + (ax - fc[0]) * k - lx) * foot_w
    leg_y = y + (fc[1] + (y - fc[1]) * k - y) * foot_w
    leg_z = lz + (fc[2] + (z - fc[2]) * k - lz) * foot_w

    qx = torso_w * tx + arm_w * arm_x + leg_w * leg_x
    qy = torso_w * y + arm_w * arm_y + leg_w * leg_y
    qz = torso_w * tz + arm_w * arm_z + leg_w * leg_z
    # Height below the neck.
    k = b["height"] / a["height"]
    p = np.column_stack([qx * k, NECK[1] + (qy - NECK[1]) * k, qz * k])

    grid = (XS, YS, ZS)
    field = RegularGridInterpolator(grid, volume, bounds_error=False, fill_value=1.0)
    gradient = [RegularGridInterpolator(grid, g, bounds_error=False, fill_value=0.0)
                for g in np.gradient(volume, STEP)]
    for _ in range(10):
        f = field(p)
        g = np.column_stack([gi(p) for gi in gradient])
        step = (f / np.maximum((g * g).sum(1), 1e-6))[:, None] * g
        length = np.linalg.norm(step, axis=1, keepdims=True)
        p -= step * np.minimum(1, .02 / np.maximum(length, 1e-9))
    p[:, 0] *= side
    return p


def write_usdz(name, vertices, faces):
    asset = RESOURCES / f"{name}.usdz"
    normals = vertex_normals(vertices, faces)
    with TemporaryDirectory() as temp:
        work = Path(temp)
        source = work / f"{name}.usda"
        source.write_text('''#usda 1.0
(
    defaultPrim = "%s"
    metersPerUnit = 1
    upAxis = "Y"
)
def Mesh "%s" {
    uniform token subdivisionScheme = "none"
    uniform token orientation = "rightHanded"
    int[] faceVertexCounts = [%s]
    int[] faceVertexIndices = [%s]
    point3f[] points = [%s]
    normal3f[] normals = [%s] (interpolation = "vertex")
}
''' % (name, name, ", ".join(["3"] * len(faces)), usd_array(faces,"%d, %d, %d"),
       usd_array(vertices,"(%.5f, %.5f, %.5f)"), usd_array(normals,"(%.5f, %.5f, %.5f)")))
        subprocess.run(["usdcat", "--flatten", source.name, "-o", f"{name}.usdc"], cwd=work, check=True)
        subprocess.run(["usdzip", f"{name}.usdz", f"{name}.usdc"], cwd=work, check=True)
        (work / f"{name}.usdz").replace(asset)
    print(f"{asset.name}: {len(vertices):,} vertices, {len(faces):,} triangles")


if __name__ == "__main__":
    # Adam is marched from his field; Eve shares his topology (same vertices, same order),
    # so the app can morph between them.
    adam_volume = sample("Adam")
    vertices, faces = march(adam_volume)
    write_usdz("Adam", vertices, faces)
    eve = morph_target(vertices, "Adam", "Eve", sample("Eve"))
    write_usdz("Eve", eve, faces)
    F = FIGURES["Adam"]
