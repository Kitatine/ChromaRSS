// Only loaded by the offline guide, never by the extension manifest.
// Use the normal content script with a local dictionary instead of the network background page.
function guideRuntime(story) {
  const text = new Map([[story.title, story.translation], ...story.paragraphs]);
  let receive;
  const chrome = {
    storage: {
      local: { get(defaults, reply) { reply({...defaults, showPill: false}); }, set() {} },
      onChanged: { addListener() {} }
    },
    runtime: {
      onMessage: { addListener(listener) { receive = listener; } },
      sendMessage({items}, reply) {
        reply({ok: true, results: items.map(item => ({id: item.id, translated: text.get(item.text)}))});
      }
    }
  };
  return {
    chrome,
    toggle() {
      return new Promise(resolve => receive({type: 'toggleTranslatePage'}, {}, resolve));
    }
  };
}
