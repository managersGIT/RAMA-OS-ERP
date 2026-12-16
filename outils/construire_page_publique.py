"""Intègre projets.html (page publique) dans index.html, isolée dans un shadow DOM.
Relancer après toute modification de projets.html :  python3 outils/construire_page_publique.py"""
import re, json, pathlib
base = pathlib.Path(__file__).resolve().parent.parent
src = (base/'projets.html').read_text()
style = re.search(r'<style>([\s\S]*?)</style>', src).group(1)
body = re.search(r'<body>([\s\S]*?)<script>', src).group(1)
js = re.search(r'<script>([\s\S]*?)</script>', src).group(1)
style = style.replace(':root{', ':host{').replace('html{scroll-behavior:smooth}', '')
style = style.replace('body{margin:0;', '.pubroot{').replace('body.embed .top,body.embed footer,body.embed .hero{display:none}', '')
style = style.replace('*{box-sizing:border-box}', '*{box-sizing:border-box}:host{display:block}')
js = js.replace('const $=s=>document.querySelector(s)', 'const $=s=>R.querySelector(s)').replace('document.querySelectorAll(', 'R.querySelectorAll(')
assert re.sub(r"document\.(body\.classList\.add\('embed'\)|createElement|head\.appendChild)", '', js).count('document.')==0, 'référence document restante'
html = f'<style>{style}</style><div class="pubroot">{body}</div>'
blob = ('<script id="pagepublique">/* généré par outils/construire_page_publique.py depuis projets.html — ne pas modifier ici */\n'
        'const PUB_HTML=' + json.dumps(html, ensure_ascii=False).replace('</', '<\\/') + ';\n'
        'function mountPublic(R){' + js + '}\n</script>\n')
p = base/'index.html'; s = p.read_text()
s = re.sub(r'<script id="pagepublique">[\s\S]*?</script>\n', '', s)
i = s.index('<script>', s.index('<body>'))
p.write_text(s[:i] + blob + s[i:])
print('page publique intégrée :', len(blob)//1024, 'Ko')
