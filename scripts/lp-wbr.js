// 使い方：npm i budoux@0.6 をしたフォルダで  node scripts/lp-wbr.js vtuber/index.html
// LPの本文に、日本語の文節ごとの改行位置（<wbr>）を入れる。CSSの word-break:keep-all と組み合わせて「変なところで改行しない」
const fs = require("fs"); const { loadDefaultJapaneseParser } = require("budoux"); const P = loadDefaultJapaneseParser();
const f = process.argv[2]; let s = fs.readFileSync(f, "utf8").replace(/<wbr>/g, "");
const a = s.indexOf("<body>"), b = s.lastIndexOf("<script>");
let body = s.slice(a, b);
const out = []; let i = 0, skip = null;
const re = /<(\/?)(\w+)[^>]*>/g; let m;
while ((m = re.exec(body))) {
  const txt = body.slice(i, m.index);
  out.push(skip || !/[\u3040-\u30ff\u4e00-\u9fff]/.test(txt) ? txt : P.parse(txt).join("<wbr>"));
  const tag = m[2].toLowerCase();
  if (!m[1] && ["svg", "style", "script"].includes(tag)) skip = skip || tag;
  else if (m[1] && tag === skip) skip = null;
  out.push(m[0]); i = re.lastIndex;
}
out.push(body.slice(i));
fs.writeFileSync(f, s.slice(0, a) + out.join("") + s.slice(b));
console.log("wbr:", (out.join("").match(/<wbr>/g) || []).length);
