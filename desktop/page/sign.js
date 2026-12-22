"use strict";
document.getElementById("name").textContent = decodeURIComponent(location.hash.slice(1)); // text, never markup: the other device chose it
document.getElementById("disconnect").addEventListener("click", () => window.novrinSign.disconnect());
