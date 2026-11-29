const $ = (id) => document.getElementById(id);
let config;
let busy = false;

function controls(disabled) {
  for (const id of ["caller", "agent", "reset", "send", "question"]) $(id).disabled = disabled;
  document.querySelectorAll(".example").forEach((button) => { button.disabled = disabled; });
}

async function post(path, body = {}) {
  const response = await fetch(path, {
    method: "POST", headers: { "Content-Type": "application/json" }, body: JSON.stringify(body),
  });
  if (!response.ok) throw new Error(await response.text());
  return response.json();
}

function selection() {
  const agent = config.agents.find((item) => item.id === $("agent").value);
  $("active-caller").textContent = $("caller").value;
  $("agent-info").textContent = `${agent.name} / saved version ${agent.version}`;
}

async function reset(initialize = false) {
  controls(true);
  try {
    config = await post("/api/session");
    if (initialize) {
      for (const caller of config.callers) $("caller").add(new Option(caller.replace("demo-", ""), caller));
      for (const agent of config.agents) $("agent").add(new Option(agent.label, agent.id));
    }
    selection();
    $("messages").replaceChildren();
    $("status").textContent = "New conversation. Try asking about the actual call history.";
    $("connection").textContent = config.auth_mode === "local" ? "Local Azure sign-in" : "Microsoft Entra";
    controls(false);
  } catch (error) {
    $("status").textContent = error.message;
    $("connection").textContent = "Not connected";
    $("reset").disabled = false;
  }
}

function message(label, text) {
  const article = document.createElement("article");
  const title = document.createElement("strong");
  const body = document.createElement("div");
  title.textContent = label;
  body.textContent = text;
  article.append(title, body);
  $("messages").append(article);
  article.scrollIntoView({ block: "nearest" });
  return article;
}

$("chat").addEventListener("submit", async (event) => {
  event.preventDefault();
  if (busy || !$("question").value.trim()) return;
  busy = true;
  const question = $("question").value.trim();
  const body = { caller: $("caller").value, agent: $("agent").value, message: question };
  message("Operator", question);
  controls(true);
  $("status").textContent = "Agent and tools are working... this may take a moment.";
  try {
    const result = await post("/api/chat", body);
    const article = message(`${result.agent.name} / v${result.agent.version}`, result.text);
    SupportSources.render(article, result);
    const details = document.createElement("details");
    const summary = document.createElement("summary");
    const evidence = document.createElement("pre");
    summary.textContent = result.tools.length ? "View actual tool and source data" : "No tool items in the response; tool use is unverified";
    evidence.textContent = JSON.stringify({ tools: result.tools, citations: result.citations }, null, 2);
    details.append(summary, evidence);
    article.append(details);
    $("status").textContent = result.approval_required
      ? "Write action awaits approval. This demo does not approve actions or change records."
      : `${result.status} | ${result.elapsed_seconds}s | ${result.response_id}`;
    $("question").value = "";
  } catch (error) {
    message("Request failed", error.message);
    $("status").textContent = "No automatic retry. Your question has been kept.";
  } finally {
    busy = false;
    controls(false);
  }
});

$("caller").addEventListener("change", () => reset());
$("agent").addEventListener("change", () => reset());
$("reset").addEventListener("click", () => reset(!config));
document.querySelectorAll(".example").forEach((button) => {
  button.addEventListener("click", () => { $("question").value = button.dataset.prompt; $("question").focus(); });
});
reset(true);
