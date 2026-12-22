// Where the picture stands on the page, and which place on the other screen a point of the page is.
const clamp = (value, low, high) => Math.min(high, Math.max(low, value));

/** The size on the page, in CSS pixels: as large as the space allows, or one pixel of the picture on one pixel of this screen. */
export function shownSize(picture, space, { real = false, ratio = 1 } = {}) {
  if (!(picture.width > 0 && picture.height > 0)) return { width: 0, height: 0 };
  const scale = real ? 1 / ratio : Math.max(0, Math.min(space.width / picture.width, space.height / picture.height));
  return { width: picture.width * scale, height: picture.height * scale };
}

/** A point of the window as 0–1 of the picture. `box` is where the picture stands now, so scrolling is already in it.
 *  Outside there is no place; while a button is held the nearest edge counts, so a drag can end at the edge. */
export function placeIn(box, point, holding = false) {
  if (!(box.width > 0 && box.height > 0)) return null;
  const x = (point.x - box.left) / box.width, y = (point.y - box.top) / box.height;
  if (!holding && (x < 0 || x > 1 || y < 0 || y > 1)) return null;
  return { x: clamp(x, 0, 1), y: clamp(y, 0, 1) };
}

export const LARGEST = 7680;
/** How large a picture to ask for: no larger than it is shown and no larger than that screen is, so nothing travels in vain. */
export function sideToAskFor(space, { real = false, ratio = 1, screen = null } = {}) {
  const all = screen ? Math.max(screen.width, screen.height) : LARGEST;
  if (real) return clamp(all, 320, LARGEST);
  const shown = screen ? shownSize(screen, space) : space;
  return clamp(Math.min(all, Math.ceil(Math.max(shown.width, shown.height) * ratio)), 320, LARGEST);
}

/** `wheelDelta` into the lines of the protocol. A notch is 120 there on every system and 3 lines; turned up and to the left is positive on both sides. */
export const lines = (delta) => clamp(delta / 40, -50, 50);
