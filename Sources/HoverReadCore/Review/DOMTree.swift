import Foundation

/// Turns a web page's DOM (as JSON from `DOMTree.script`, run in a WebKit view) into the same
/// `WebNode` tree the Accessibility API gives, so `ArticleExtractor` can read pages you only have
/// a link to. Elements map to the roles Safari would report: `<main>` → AXLandmarkMain,
/// `<nav>` → AXLandmarkNavigation, `<h2>` → AXHeading level 2, `<table>` → AXTable, and so on.
public enum DOMTree {
    /// JavaScript that returns the page as compact JSON:
    /// r role, s subrole, i id, c classes, l label, v text, n level, h column headers, k children.
    public static let script = #"""
    (() => {
      let budget = 30000;
      const inlineTags = new Set(['A','SPAN','STRONG','B','EM','I','CODE','MARK','SUP','SUB','SMALL','TIME','ABBR','CITE','Q','U','S','KBD','VAR','LABEL','FONT','DEL','INS']);
      const skipTags = new Set(['SCRIPT','STYLE','NOSCRIPT','TEMPLATE','SVG','IMG','PICTURE','VIDEO','AUDIO','CANVAS','IFRAME','OBJECT','EMBED','HEAD','META','LINK']);
      const controls = {BUTTON:'AXButton',INPUT:'AXTextField',SELECT:'AXPopUpButton',TEXTAREA:'AXTextArea'};
      const landmarkRoles = {main:'AXLandmarkMain',navigation:'AXLandmarkNavigation',banner:'AXLandmarkBanner',
        contentinfo:'AXLandmarkContentInfo',complementary:'AXLandmarkComplementary',search:'AXLandmarkSearch',
        form:'AXLandmarkForm',dialog:'AXApplicationDialog',alertdialog:'AXApplicationAlertDialog',article:'AXDocumentArticle'};
      const inSection = el => el.parentElement && el.parentElement.closest('article,main,section,aside,nav');
      function node(el) {
        if (budget-- <= 0) return null;
        if (el.nodeType === 3) {
          const t = el.nodeValue.replace(/\s+/g, ' ');
          return t.trim() ? {r:'AXStaticText', v:t} : null;
        }
        if (el.nodeType !== 1 || skipTags.has(el.tagName)) return null;
        if (el.getAttribute('aria-hidden') === 'true' || el.hidden) return null;
        const style = getComputedStyle(el);
        if (style.display === 'none' || style.visibility === 'hidden') return null;
        const tag = el.tagName, role = (el.getAttribute('role') || '').toLowerCase();
        const o = {r:'AXGroup'};
        if (el.id) o.i = el.id;
        if (el.classList.length) o.c = Array.from(el.classList);
        const label = el.getAttribute('aria-label'); if (label) o.l = label;
        if (controls[tag] || role === 'button') { o.r = controls[tag] || 'AXButton'; return o; }
        if (/^H[1-6]$/.test(tag) || role === 'heading') { o.r = 'AXHeading'; o.n = +(el.getAttribute('aria-level') || tag[1] || 2); }
        else if (tag === 'MAIN') o.s = 'AXLandmarkMain';
        else if (tag === 'ARTICLE') o.s = 'AXDocumentArticle';
        else if (tag === 'NAV') o.s = 'AXLandmarkNavigation';
        else if (tag === 'ASIDE') o.s = 'AXLandmarkComplementary';
        else if (tag === 'HEADER' && !inSection(el)) o.s = 'AXLandmarkBanner';
        else if (tag === 'FOOTER' && !inSection(el)) o.s = 'AXLandmarkContentInfo';
        else if (tag === 'FORM') o.s = 'AXLandmarkForm';
        else if (tag === 'DIALOG') o.s = 'AXApplicationDialog';
        else if (tag === 'UL' || tag === 'OL') o.r = 'AXList';
        else if (tag === 'DL') { o.r = 'AXList'; o.s = 'AXDescriptionList'; }
        else if (tag === 'DT') o.s = 'AXTerm';
        else if (tag === 'PRE') o.s = 'AXPreformattedStyleGroup';
        else if (tag === 'TABLE') { o.r = 'AXTable'; o.h = !!el.querySelector('th'); }
        else if (tag === 'TR') o.r = 'AXRow';
        else if (tag === 'TD' || tag === 'TH') o.r = 'AXCell';
        else if (tag === 'A') o.r = 'AXLink';
        else if (tag === 'STRONG' || tag === 'B') o.s = 'AXStrongStyleGroup';
        else if (tag === 'EM' || tag === 'I') o.s = 'AXEmphasisStyleGroup';
        else if (tag === 'CODE') o.s = 'AXCodeStyleGroup';
        else if (tag === 'SUP') o.s = 'AXSuperscriptStyleGroup';
        else if (tag === 'DETAILS' && !el.open) return null;
        else if (inlineTags.has(tag) || style.display.startsWith('inline')) o.s = 'HRInline';
        if (landmarkRoles[role]) o.s = landmarkRoles[role];
        const kids = [];
        // Table sections (thead, tbody) are flattened so rows sit right under the table.
        const children = tag === 'TABLE' ? el.querySelectorAll(':scope > tr, :scope > * > tr') : el.childNodes;
        for (const c of children) { const k = node(c); if (k) kids.push(k); }
        if (kids.length) o.k = kids;
        return o;
      }
      return JSON.stringify({r:'AXWebArea', k:[node(document.body)].filter(Boolean), t:document.title});
    })()
    """#

    /// The page tree and its title.
    public static func parse(_ json: Data) -> (page: WebNode, title: String)? {
        guard let root = try? JSONSerialization.jsonObject(with: json) as? [String: Any] else { return nil }
        var count = 0
        func build(_ o: [String: Any]) -> WebNode {
            count += 1
            var n = WebNode(role: o["r"] as? String ?? "AXGroup", subrole: o["s"] as? String ?? "",
                            domID: o["i"] as? String ?? "", classes: o["c"] as? [String] ?? [],
                            label: o["l"] as? String ?? "", value: o["v"] as? String ?? "",
                            level: (o["n"] as? NSNumber)?.intValue ?? 0, hasColumnHeaders: o["h"] as? Bool ?? false)
            n.children = (o["k"] as? [[String: Any]] ?? []).map(build)
            return n
        }
        let page = build(root)
        return count > 1 ? (page, root["t"] as? String ?? "") : nil
    }
}
