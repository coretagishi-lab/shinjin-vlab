// 日本語の改行を、ことばの切れ目でそろえる（2026-12-16 田岸さん「改行が微妙」）
// BudouX（Google、Apache-2.0、js/budoux-ja.min.js）で、見出し・文の中にことばの切れ目を入れる
(function () {
  var SEL = "h1,h2,h3,h4,.lead,p,li,summary,dt,dd,.cta-note,.kicker,.card h3,.steps b,.steps span";
  function run() {
    if (!window.customElements || !customElements.get("budoux-ja")) return;
    var all = Array.prototype.slice.call(document.querySelectorAll(SEL));
    all.forEach(function (el) {
      if (el.closest("budoux-ja") || (el.parentElement && el.parentElement.closest(SEL))) return;   // いちばん外側だけ
      if (!/[぀-ヿ一-鿿]/.test(el.textContent || "")) return;
      // 横並び（flex・grid）の箱は、中身をまとめると並びが崩れるので、子どもごとに入れる
      var d = getComputedStyle(el).display;
      var targets = /flex|grid/.test(d) ? Array.prototype.slice.call(el.children) : [el];
      targets.forEach(function (t) {
        if (!/[\u3040-\u30ff\u4e00-\u9fff]/.test(t.textContent || "") || t.querySelector("budoux-ja")) return;
        var w = document.createElement("budoux-ja");
        while (t.firstChild) w.appendChild(t.firstChild);
        t.appendChild(w);
      });
    });
  }
  if (document.readyState === "loading") document.addEventListener("DOMContentLoaded", run); else run();
})();
