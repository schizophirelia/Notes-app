/* The app's calculator: works out one nerdamer expression and answers in JSON. */
function notesCalc(expr) {
  try {
    var r = nerdamer(expr);
    var exact = r.toString();
    var dec = null;
    try {
      var d = r.evaluate().text('decimals');
      if (/^\[?-?[0-9.e+-]+(,-?[0-9.e+-]+)*\]?$/.test(d)) dec = d;
    } catch (e) {}
    var tex = null;
    try { tex = r.toTeX(); } catch (e) {}
    var unsolved = /(defint|integrate|limit|diff)\(/.test(exact);
    return JSON.stringify({ ok: true, exact: exact, decimal: dec, tex: tex, unsolved: unsolved });
  } catch (e) {
    return JSON.stringify({ ok: false, error: String((e && e.message) || e) });
  }
}
