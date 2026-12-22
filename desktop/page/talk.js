// Asking the app, saying what came of it, and questions to the person.
const $ = (id) => document.getElementById(id);

let clearing = 0;
export function say(words) {
  $("said").textContent = words;
  clearTimeout(clearing);
  clearing = setTimeout(() => { $("said").textContent = ""; }, 7000);
}
/** Calls the app. A problem is said in its own words, and the answer is then undefined. */
export async function call(name, ...args) {
  const { data, problem } = await window.novrinRemote[name](...args);
  if (problem) { say(problem.message); return undefined; }
  return data ?? null;
}

let answer = null;
function finish(value) { const done = answer; answer = null; done?.(value); }
/** A question: true or false; with `value` it asks for a name and gives it, or null. Only the button says yes. */
export function ask({ title, words = "", yes, no = "Cancel", value }) {
  finish(null);
  if ($("ask").open) $("ask").close("no");
  $("ask-title").textContent = title; $("ask-text").textContent = words; $("ask-yes").textContent = yes; $("ask-no").textContent = no;
  $("ask-field").hidden = value === undefined;
  $("ask-value").value = value ?? "";
  $("ask").returnValue = "no";
  $("ask").showModal();
  (value === undefined ? $("ask-no") : $("ask-value")).focus();
  return new Promise((done) => { answer = (said) => done(value === undefined ? said === "yes" : said === "yes" ? $("ask-value").value.trim() : null); });
}
/** The question is out of date: nobody answered. */
export const dropQuestion = () => { if ($("ask").open) { finish("no"); $("ask").close("no"); } };
$("ask").addEventListener("close", () => { if (!$("ask").open) finish($("ask").returnValue); });
$("ask").addEventListener("cancel", () => { $("ask").returnValue = "no"; });
// Enter in the name field means the strong button, not the first one.
$("ask-value").addEventListener("keydown", (event) => { if (event.key === "Enter" && !event.isComposing) { event.preventDefault(); $("ask-yes").click(); } });
