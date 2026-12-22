// Draws the pictures in the order they came: every part of one, then the word that it is drawn, then the next.
export function createPainter({ decode, resize, draw, drawn }) {
  let session = 0, size = null, last = Promise.resolve();
  async function paint(picture, decoding) {
    let parts = [], well = false;
    try {
      parts = await decoding;
      if (picture.session !== session) return; // that session is over; nobody waits for an answer
      if (picture.whole) { size = { width: picture.width, height: picture.height }; resize(size); }
      if (size?.width === picture.width && size.height === picture.height) { // a change needs the picture it changes
        picture.parts.forEach(({ x, y, w, h }, i) => draw(parts[i], x, y, w, h));
        well = true;
      }
    } catch (error) { console.error("A picture could not be drawn", error); } finally { for (const part of parts) part.close?.(); }
    drawn(picture.session, picture.id, well);
  }
  return {
    add(picture) {
      if (picture.session < session) return last;
      if (picture.session > session) { session = picture.session; size = null; }
      const decoding = Promise.all(picture.parts.map((part) => decode(part.jpeg))); // at once; only the drawing waits its turn
      decoding.catch(() => {});
      return last = last.then(() => paint(picture, decoding));
    },
  };
}
