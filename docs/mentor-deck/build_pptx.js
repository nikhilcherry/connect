const pptxgen = require("pptxgenjs");
const path = require("path"), os = require("os");
// Folder holding scripts/apply_theme.js (not in this repo).
const SK = process.env.PPTX_TOOLS || ".";
const { applyTheme } = require(path.resolve(SK, "scripts/apply_theme.js"));
const IMG = __dirname + "/";
const OUT = path.join(__dirname, "../Connect-mentor-deck.pptx");

const RAW = path.join(os.tmpdir(), "connect-deck-raw.pptx");

const THEME = { name: "Connect", headFontFace: "Calibri", bodyFontFace: "Calibri",
  colors: { dk1:"171335", lt1:"FFFFFF", dk2:"575279", lt2:"EEEDF8", accent1:"5A45C9", accent2:"3C2C93",
    accent3:"E2DEF7", accent4:"D9540C", accent5:"16775B", accent6:"DAD7EC", hlink:"5A45C9", folHlink:"3C2C93" } };
const GROUND="EEEDF8", LINE="DAD7EC";

const pres = new pptxgen();
pres.layout = "LAYOUT_WIDE";
pres.theme = { headFontFace: "Calibri", bodyFontFace: "Calibri" };
pres.title = "Connect"; pres.author = "Nikhil";
const C = pres.SchemeColor;

const mk = (title, w, fs, y, h) => pres.defineSlideMaster({ title, background: { color: GROUND },
  slideNumber: { x: 12.2, y: 6.95, w: 0.6, h: 0.3, fontSize: 11, color: C.text2, align: "right" },
  objects: [{ placeholder: { options: { name: "title", type: "title", x: 0.88, y: y || 0.95, w, h: h || 1.5, fontSize: fs, bold: true, color: C.text1, align: "left", valign: "top", margin: 0 }, text: "" } }] });
mk("TITLE_ONLY", 11.2, 40); mk("TITLE_N", 6.3, 40); mk("TITLE_M", 7.9, 38); mk("COVER", 6.7, 40, 1.95, 1.7);
const label = (s, t, y = 0.55) => s.addText(t.toUpperCase(), { x: 0.88, y, w: 8, h: 0.3, fontSize: 11, bold: true, charSpacing: 3, color: C.text2, margin: 0, isTextBox: true });
const chip = (s, x, y, w, t, kind, name) => {
  const k = { ok: [ "DDF1EA", C.accent5 ], warn: [ "FBE6DA", C.accent4 ], v: [ C.accent3, C.accent2 ] }[kind || "ok"];
  s.addShape(pres.ShapeType.roundRect, { x, y, w, h: 0.32, rectRadius: 0.08, fill: { color: k[0] }, line: { color: k[0] }, objectName: name });
  s.addText(t, { x, y, w, h: 0.32, fontSize: 10, bold: true, charSpacing: 1.5, color: k[1], align: "center", valign: "middle", margin: 0, isTextBox: true });
};
const tile = (s, x, y, w, h, icon, title, desc, name, chev) => {
  s.addShape(pres.ShapeType.roundRect, { x, y, w, h, rectRadius: 0.14, fill: { color: C.background1 }, line: { color: C.accent6, width: 1.25 }, objectName: name });
  const ic = Math.min(0.55, h - 0.3);
  s.addShape(pres.ShapeType.roundRect, { x: x + 0.22, y: y + (h - ic) / 2, w: ic, h: ic, rectRadius: 0.1, fill: { color: C.accent3 }, line: { color: C.accent3 } });
  s.addText(icon, { x: x + 0.22, y: y + (h - ic) / 2, w: ic, h: ic, fontSize: 18, bold: true, color: C.accent2, align: "center", valign: "middle", margin: 0, isTextBox: true });
  const tx = x + 0.22 + ic + 0.22, tw = w - (tx - x) - (chev ? 0.6 : 0.25);
  if (desc) s.addText([{ text: title, options: { fontSize: 18, bold: true, color: C.text1, breakLine: true } }, { text: desc, options: { fontSize: 14, color: C.text2 } }],
    { x: tx, y: y + 0.08, w: tw, h: h - 0.16, valign: "middle", margin: 0, isTextBox: true });
  else s.addText(title, { x: tx, y, w: tw, h, fontSize: 20, bold: true, color: C.text1, valign: "middle", margin: 0, isTextBox: true });
  if (chev) s.addText("›", { x: x + w - 0.55, y, w: 0.35, h, fontSize: 24, color: C.text2, align: "center", valign: "middle", margin: 0, isTextBox: true });
};
const phone = (s, x, y, w, img, name) => {
  const h = w * 800 / 360, f = 0.12;
  s.addShape(pres.ShapeType.roundRect, { x, y, w: w + 2 * f, h: h + 2 * f, rectRadius: 0.3, fill: { color: C.text1 }, line: { color: C.text1 }, shadow: { type: "outer", color: "171335", opacity: 0.25, blur: 14, offset: 5, angle: 90 }, objectName: name });
  s.addImage({ path: IMG + img, x: x + f, y: y + f, w, h, altText: "Screenshot from the Connect app" });
};
const para = (s, t, x, y, w, h, o = {}) => s.addText(t, Object.assign({ x, y, w, h, fontSize: 18, color: C.text2, valign: "top", margin: 0, isTextBox: true }, o));
const card = (s, x, y, w, h, name) => s.addShape(pres.ShapeType.roundRect, { x, y, w, h, rectRadius: 0.16, fill: { color: C.background1 }, line: { color: C.accent6, width: 1.25 }, objectName: name });

const anim = {}; // slide index -> ordered objectNames
let n = 0;
const slide = (master) => { n++; return pres.addSlide({ masterName: master || "TITLE_ONLY" }); };

// 1 cover
let s = slide("COVER");
label(s, "iQOO Hackathon · Mobility", 0.7);
para(s, "Connect", 0.88, 1.35, 4, 0.5, { fontSize: 24, bold: true });
s.addText([{ text: "Reach any car's owner.", options: { breakLine: true } }, { text: "Keep your number.", options: { color: C.accent1 } }], { placeholder: "title" });
para(s, "A QR on the windshield turns “whose car is this?” into a private chat. Strangers never see a name, a number or the plate.", 0.88, 3.95, 5.6, 1.4, { fontSize: 18 });
phone(s, 7.4, 0.85, 2.5, "home.png", "phone1"); phone(s, 10.1, 1.3, 2.5, "tag.png", "phone2");
s.addNotes("Connect lets anyone reach a car's owner without sharing a phone number. Open with this, then go straight to the strongest feature: it works without signal.");
anim[n] = ["phone1", "phone2"];

// 2 sound
s = slide(); label(s, "Works with no signal");
s.addText("Blocked in a basement? The phone talks to other phones with sound.", { placeholder: "title" });
card(s, 0.88, 2.65, 11.57, 3.15, "soundcard");
chip(s, 1.12, 2.87, 1.65, "REAL RECORDING", "v");
para(s, "An iQOO's speaker, heard by a laptop mic on a desk. Each blob is part of the message.", 2.95, 2.87, 9, 0.32, { fontSize: 14, valign: "middle" });
s.addImage({ path: IMG + "spec_crop.png", x: 1.12, y: 3.4, w: 11.09, h: 2.3, altText: "Spectrogram of the sound link recording", objectName: "spec" });
para(s, "The plate and the problem go out as a short burst most people can't hear. Any Connect phone nearby picks it up, and carries it to the owner when it's back online.", 0.88, 6.0, 11.4, 0.8, { fontSize: 16 });
s.addNotes("This is the real recording from our test phone. The two bands are the inaudible burst. Be upfront: two phones answering each other live in a real basement is not tested yet.");
anim[n] = ["soundcard", "spec"];

// 3 models
s = slide(); label(s, "Built by us");
s.addText("Our own models, trained for Indian plates and damage.", { placeholder: "title" });
[["▭", "Plate reader", "Got more plates right than the off-the-shelf reader we compared against."],
 ["◎", "Plate finder", "Improved a lot after training on close-up, dirty, worn plates, the way people really photograph them."],
 ["!", "Damage check", "Spots dents, scratches, cracks and broken glass, with a rough repair range. An estimate, never a quote."]]
 .forEach((r, i) => tile(s, 0.88, 2.75 + i * 1.38, 8.1, 1.2, r[0], r[1], r[2], "m" + i));
card(s, 9.35, 2.75, 3.1, 3.96, "mcard");
chip(s, 9.6, 3.0, 1.7, "ON THIS PHONE", "ok");
para(s, "Everything runs offline on the phone. Nothing is uploaded.", 9.6, 3.55, 2.6, 1.3, { fontSize: 16, color: C.text1 });
para(s, "Tested on small sets of real photos, so promising, not proven.", 9.6, 5.0, 2.6, 1.4, { fontSize: 14 });
s.addNotes("We trained these ourselves on Indian plates. We tested on small sets of real photos, so we call it promising, not proven. Do not quote numbers unless asked.");
anim[n] = ["m0", "m1", "m2", "mcard"];

// 4 plate
s = slide("TITLE_N"); label(s, "No sticker needed");
s.addText("Point the camera at the plate.", { placeholder: "title" });
para(s, "The phone finds the plate live, reads it, and opens a private chat if the owner is on Connect.", 0.88, 2.75, 6.0, 1.1, { fontSize: 18 });
tile(s, 0.88, 4.2, 6.2, 1.15, "1", "Two accounts, one plate?", "It returns nothing, so nobody receives someone else's messages.", "t1");
tile(s, 0.88, 5.55, 6.2, 1.15, "2", "Nothing is uploaded", "while you look around. Only the final lookup is sent.", "t2");
phone(s, 7.5, 0.85, 2.3, "live-plate.png", "phone1"); phone(s, 10.15, 1.3, 2.3, "plate.png", "phone2");
s.addNotes("Live camera view: our detector boxes the plate, tap to read it. If a plate belongs to two accounts we return nothing, so squatters get no messages.");
anim[n] = ["phone1", "phone2", "t1", "t2"];

// 5 privacy
s = slide("TITLE_M"); label(s, "The basics");
s.addText("Two people talk. Neither learns who the other is.", { placeholder: "title" });
card(s, 0.88, 3.0, 7.4, 1.35, "c1"); card(s, 0.88, 4.55, 7.4, 1.65, "c2");
para(s, "A STRANGER SEES", 1.15, 3.2, 6.8, 0.3, { fontSize: 11, bold: true, charSpacing: 3 });
para(s, "The car's colour and model, and the owner's replies.", 1.15, 3.6, 6.9, 0.6, { fontSize: 17, color: C.text1 });
para(s, "THEY NEVER SEE", 1.15, 4.75, 6.8, 0.3, { fontSize: 11, bold: true, charSpacing: 3 });
para(s, "A name, a number, an address or the plate. Parking, documents and fuel logs stay on the owner's phone.", 1.15, 5.15, 6.9, 0.9, { fontSize: 17, color: C.text1 });
para(s, "One secure door checks the person is really at the car before any message goes through.", 0.88, 6.35, 7.4, 0.6, { fontSize: 14 });
phone(s, 9.3, 0.6, 2.7, "tag.png", "phone1");
s.addNotes("A stranger types the last four plate characters to prove they are there. They never see a name, number or the full plate.");
anim[n] = ["c1", "c2", "phone1"];

// 6 around the car
s = slide("TITLE_M"); label(s, "Around the car");
s.addText("It keeps helping when you're away.", { placeholder: "title" });
[["◉", "Witness mode", "Leave a phone on the dashboard. If someone bumps the car, it saves the plates it saw."],
 ["⛨", "Drive Mode", "Crash detection, one-tap emergency call, trips family can follow, and road hazards ahead."],
 ["文", "Your language", "English, Hindi, Kannada, Tamil. Translated on the phone, so both read their own."],
 ["○", "Offline first", "Opens on your car and alerts with no signal. The same alert never arrives twice."]]
 .forEach((r, i) => tile(s, 0.88, 2.55 + i * 1.13, 7.8, 1.0, r[0], r[1], r[2], "a" + i, true));
phone(s, 9.3, 0.6, 2.7, "alert-translate.png", "phone1");
s.addNotes("Witness mode and Drive Mode are built but Witness has only been tried on an emulator. The language bridge translates on the phone.");
anim[n] = ["a0", "a1", "a2", "a3", "phone1"];

// 7 status
s = slide(); label(s, "Where we are");
s.addText("Honest status", { placeholder: "title" });
card(s, 0.88, 2.65, 5.7, 3.3, "w"); card(s, 6.75, 2.65, 5.7, 3.3, "p");
chip(s, 1.2, 2.95, 1.3, "WORKING", "ok"); chip(s, 7.07, 2.95, 1.9, "STILL TO PROVE", "warn");
para(s, "The chat and tags, the plate finder, the damage check, Drive Mode and Witness mode on an emulator, and the sound link on real iQOO phones. It costs nothing to run.", 1.2, 3.55, 5.1, 2.3, { fontSize: 18, color: C.text1 });
para(s, "Two phones answering each other in a real basement. Witness mode on a real car. Reading worn two-wheeler plates, which is still our weak spot.", 7.07, 3.55, 5.1, 2.3, { fontSize: 18, color: C.text1 });
s.addNotes("Saying what is not proven yet builds trust with the mentors.");
anim[n] = ["w", "p"];

// 8 ask
s = slide(); label(s, "Your advice");
s.addText("What would you do next?", { placeholder: "title" });
["Housing societies first, or tags through insurers and dealers?", "Is the sound link a product for dead zones, or just a feature?", "How do we collect more real plate photos without privacy trouble?"]
 .forEach((t, i) => tile(s, 0.88, 2.75 + i * 1.3, 11.0, 1.1, String(i + 1), t, null, "q" + i, true));
para(s, "github.com/nikhilcherry/connect", 0.88, 6.8, 6, 0.3, { fontSize: 12 });
s.addNotes("Three questions: distribution, whether the sound link is a product, and how to get more real plate data.");
anim[n] = ["q0", "q1", "q2"];

(async () => {
  await pres.writeFile({ fileName: RAW });
  await applyTheme(RAW, THEME);
  require("fs").writeFileSync("anim.json", JSON.stringify(anim));
  console.log("built", n);
})();
