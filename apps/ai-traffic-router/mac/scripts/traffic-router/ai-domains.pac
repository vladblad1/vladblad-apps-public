function FindProxyForURL(url, host) {
  var d = ["anthropic.com", "claude.ai", "claude.com", "claudeusercontent.com", "claudemcpcontent.com", "claude.app", "openai.com", "chatgpt.com", "oaistatic.com", "oaiusercontent.com", "gemini.google.com", "notebooklm.google.com", "notebooklm.google", "aistudio.google.com", "antigravity.google", "antigravity.google.com", "perplexity.ai", "pplx.ai", "grok.com", "x.ai", "copilot.microsoft.com", "elevenlabs.io", "elevenreader.io", "11.ai", "tldv.io", "deepl.com"];
  for (var i = 0; i < d.length; i++) {
    if (host == d[i] || dnsDomainIs(host, "." + d[i])) return "PROXY 127.0.0.1:10809";
  }
  return "DIRECT";
}
