// The demonstration at the top. Nothing here listens or sends anything.
const WHAT = [
  { say: "Oh, I need to bring my dog. No, I mean my cat.", parts: [["Oh, ", 0], ["I need to bring my ", 1], ["dog. No, I mean my ", 0], ["cat.", 1]], note: "With the clean-up model, a separate download, corrections are applied for you." },
  { say: "Tuesday afternoon works for the review.", note: "It goes wherever your cursor is: a mail, a chat, a document." },
  { say: "Дякую, все отримав.", note: "Ukrainian, one of three languages that come with the app." },
];
const calm = matchMedia("(prefers-reduced-motion: reduce)").matches;
const keys = document.getElementById("keys"), words = document.getElementById("words"), note = document.getElementById("note"), box = document.getElementById("try");
let turn = 0, at = 0, timer = 0, held = false, level = 0;

function typeOn() {
  const { say } = WHAT[turn];
  at = say.indexOf(" ", at + 1);
  if (at < 0) at = say.length;
  words.textContent = say.slice(0, at);
  if (at < say.length) timer = setTimeout(typeOn, 190);
}

function press() {
  if (held) return;
  held = true;
  clearTimeout(timer);
  box.classList.add("held");
  keys.querySelector(".press").textContent = "Listening… let go when done";
  words.textContent = "";
  note.textContent = "A small demonstration. This page does not listen.";
  at = 0;
  timer = setTimeout(typeOn, 260);
}

function release() {
  if (!held) return;
  held = false;
  clearTimeout(timer);
  box.classList.remove("held");
  keys.querySelector(".press").textContent = "Press and hold again";
  const { say, parts, note: about } = WHAT[turn];
  words.textContent = say;
  if (parts) {
    words.replaceChildren(...parts.map(([text, stays]) => Object.assign(document.createElement(stays ? "span" : "del"), { textContent: text })));
    timer = setTimeout(() => { words.textContent = parts.filter((p) => p[1]).map((p) => p[0]).join(""); }, 1300);
  }
  note.textContent = about;
  turn = (turn + 1) % WHAT.length;
}

keys.addEventListener("pointerdown", (e) => { keys.setPointerCapture(e.pointerId); press(); });
for (const over of ["pointerup", "pointercancel", "blur"]) keys.addEventListener(over, release);
keys.addEventListener("keydown", (e) => { if (e.key === " " || e.key === "Enter") { e.preventDefault(); press(); } });
keys.addEventListener("keyup", release);
keys.addEventListener("contextmenu", (e) => e.preventDefault());

// The line of bars: it rests while nobody speaks.
const canvas = document.getElementById("flow"), pen = canvas.getContext("2d");
let wide = 0, high = 0, seen = true;
function fit() {
  const dots = Math.min(devicePixelRatio, 2);
  wide = canvas.clientWidth; high = canvas.clientHeight;
  canvas.width = wide * dots; canvas.height = high * dots;
  pen.setTransform(dots, 0, 0, dots, 0, 0);
  draw(0);
}
function draw(ms) {
  level += ((held ? 1 : 0.16) - level) * 0.09;
  pen.clearRect(0, 0, wide, high);
  const t = ms / 1000, step = 13;
  for (let i = 0, x = (wide % step) / 2; x < wide; i++, x += step) {
    const swell = 0.5 + 0.5 * Math.sin(x / 210 - t * 1.3);
    const beat = Math.abs(Math.sin(i * 1.7 + t * 5.1) * Math.sin(i * 0.61 - t * 3.3));
    const h = Math.max(5, high * level * (0.25 + 0.75 * swell) * (0.2 + 0.8 * beat));
    pen.fillStyle = `rgb(179 38 46 / ${0.22 + 0.6 * level})`;
    pen.beginPath();
    pen.roundRect(x, (high - h) / 2, 5, h, 2.5);
    pen.fill();
  }
  if (!calm && seen) requestAnimationFrame(draw);
}
new ResizeObserver(fit).observe(canvas);
new IntersectionObserver(([e]) => { const back = e.isIntersecting && !seen; seen = e.isIntersecting; if (back && !calm) requestAnimationFrame(draw); }).observe(canvas);

// The video: one big button until it plays, then the browser's own controls. Without this script the controls are there
// from the start. Nothing of the film is loaded before.
const video = document.getElementById("video"), play = document.getElementById("play");
video.controls = false;
play.hidden = false;
play.addEventListener("click", () => {
  play.hidden = true;
  video.controls = true;
  video.focus();
  video.play();
});
