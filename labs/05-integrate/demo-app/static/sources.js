(() => {
  function safeUrl(value) {
    if (typeof value !== "string") return null;
    try {
      const url = new URL(value);
      return url.protocol === "https:" && !url.username && !url.password ? url.href : null;
    } catch {
      return null;
    }
  }

  function decode(value) {
    if (typeof value !== "string") return value;
    try { return JSON.parse(value); } catch { return null; }
  }

  function sourceTitle(url, title) {
    if (typeof title === "string" && title.trim() && title !== url) return title;
    const filename = new URL(url).pathname.split("/").pop();
    try { return decodeURIComponent(filename) || url; } catch { return filename || url; }
  }

  function getSources(result) {
    const sources = new Map();
    for (const citation of result.citations || []) {
      const url = citation?.type === "url_citation" && safeUrl(citation.url);
      if (url && !sources.has(url)) {
        sources.set(url, { url, title: sourceTitle(url, citation.title), excerpts: [], number: sources.size + 1 });
      }
    }
    function addPassage(data, uri) {
      if (!data || typeof data !== "object") return;
      const source = sources.get(safeUrl(data.blob_url || uri));
      if (!source || typeof data.snippet !== "string") return;
      const heading = data.snippet.match(/^# (.+)\r?$/m);
      if (heading) source.title = heading[1].trim();
      if (!source.excerpts.includes(data.snippet)) source.excerpts.push(data.snippet);
    }
    for (const tool of result.tools || []) {
      if (tool.type !== "mcp_call" || tool.error || tool.status !== "completed"
          || !/(?:^|___)knowledge_base_retrieve$/.test(tool.name || "")) continue;
      const output = decode(tool.output);
      if (Array.isArray(output)) {
        for (const block of output) {
          const reference = decode(block?.text);
          if (reference?.kind === "reference") addPassage(reference.sourceData, reference.uri);
        }
      } else if (Array.isArray(output?.documents)) {
        for (const document of output.documents) addPassage(decode(document?.content));
      }
    }
    return [...sources.values()];
  }

  function citationRanges(result, sources) {
    const text = Array.from(result.text || "");
    const ranges = [];
    let cursor = 0;
    const citations = (result.citations || []).filter(Boolean).slice().sort((a, b) => a.start_index - b.start_index);
    for (const citation of citations) {
      const source = sources.find(item => item.url === safeUrl(citation.url));
      const start = citation.start_index, end = citation.end_index;
      if (!source || !Number.isInteger(start) || !Number.isInteger(end)
          || start < cursor || end <= start || end > text.length) continue;
      // Only replace actual citation markers, never ordinary answer text.
      if (!/^【[^】]+】$/.test(text.slice(start, end).join(""))) continue;
      ranges.push({ start, end, source });
      cursor = end;
    }
    return ranges;
  }

  function link(source, label) {
    const anchor = document.createElement("a");
    anchor.href = source.url;
    anchor.target = "_blank";
    anchor.rel = "noopener noreferrer";
    anchor.textContent = label;
    return anchor;
  }

  function render(article, result) {
    const sources = getSources(result);
    const body = article.querySelector(":scope > div");
    const text = Array.from(result.text || "");
    body.replaceChildren();
    let cursor = 0;
    for (const range of citationRanges(result, sources)) {
      body.append(document.createTextNode(text.slice(cursor, range.start).join("")));
      const anchor = link(range.source, `[${range.source.number}]`);
      anchor.className = "citation";
      anchor.title = range.source.title;
      anchor.setAttribute("aria-label", `Source ${range.source.number}: ${range.source.title}`);
      body.append(anchor);
      cursor = range.end;
    }
    body.append(document.createTextNode(text.slice(cursor).join("")));
    article.querySelector(":scope > .sources")?.remove();
    if (!sources.length) return;

    const section = document.createElement("section");
    section.className = "sources";
    section.setAttribute("aria-label", "Sources");
    const heading = document.createElement("h3");
    heading.textContent = "Sources";
    const list = document.createElement("ol");
    for (const source of sources) {
      const item = document.createElement("li");
      const title = document.createElement("strong");
      title.textContent = source.title;
      const url = document.createElement("p");
      url.append(link(source, source.url));
      item.append(title, url);
      if (source.excerpts.length) {
        const details = document.createElement("details");
        const summary = document.createElement("summary");
        const passages = document.createElement("pre");
        summary.textContent = `Retrieved passages (${source.excerpts.length})`;
        passages.textContent = source.excerpts.join("\n\n---\n\n");
        details.append(summary, passages);
        item.append(details);
      }
      list.append(item);
    }
    const note = document.createElement("p");
    note.textContent = "Blob links require Azure access. Retrieved passages are excerpts, not the full document.";
    section.append(heading, list, note);
    body.after(section);
  }

  globalThis.SupportSources = { getSources, citationRanges, render };
  if (typeof module !== "undefined") module.exports = globalThis.SupportSources;
})();
