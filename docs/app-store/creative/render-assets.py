from pathlib import Path
import html

root = Path(__file__).resolve().parent
copy = {
'en-US': dict(heading='Your health.<br>Your server.', search='Sleep. Activity.<br>Your dashboard.', desc='Sleep, activity and recovery.<br>A clearer view of your everyday.', note='Requires your own compatible server'),
'ru': dict(heading='Ваше здоровье.<br>Ваш сервер.', search='Сон. Активность.<br>Ваша сводка.', desc='Сон, активность и восстановление.<br>Ваши показатели день за днём.', note='Нужен собственный совместимый сервер'),
}
css = '''
*{box-sizing:border-box}html,body{margin:0;padding:0}body{font-family:-apple-system,BlinkMacSystemFont,"Helvetica Neue",Arial,sans-serif;color:#242632;background:#fcfaf7}main{position:relative;overflow:hidden;background:radial-gradient(ellipse at 91% 75%,#e7e0f4 0%,transparent 48%),radial-gradient(ellipse at 34% 6%,#fff 0%,transparent 60%),#fcfaf7}.header{width:3840px;height:1646px}.search{width:1920px;height:1280px}.copy{position:absolute;z-index:3}.header .copy{left:340px;top:310px;width:1770px}.search .copy{left:130px;top:260px;width:920px}.brand{display:flex;align-items:center;gap:28px;font-size:58px;font-weight:600;letter-spacing:-1.7px}.brand img{width:96px;height:96px;border-radius:23px;box-shadow:0 8px 25px #36304a0b}.header h1{font-size:178px;line-height:1.04;letter-spacing:-8px;margin:70px 0 44px;font-weight:650}.search h1{font-size:97px;line-height:1.08;letter-spacing:-4.6px;margin:55px 0 35px;font-weight:650}.desc{font-size:58px;line-height:1.38;color:#666879;letter-spacing:-1.8px}.note{display:flex;align-items:center;gap:18px;font-size:39px;line-height:1.35;color:#6a6572;margin-top:66px;letter-spacing:-.8px}.note:before{content:"";width:12px;height:12px;border-radius:50%;background:#e91148;flex:none}.phone{position:absolute;border:10px solid #252834;border-radius:86px;overflow:hidden;background:#252834;box-shadow:0 30px 80px #30274930}.phone img{display:block;width:100%;height:auto}.header .front{width:600px;left:2210px;top:160px;z-index:2;transform:rotate(-5deg)}.header .back{width:550px;left:2890px;top:330px;z-index:1;transform:rotate(5deg)}.search .brand{font-size:36px;letter-spacing:-.8px;gap:18px}.search .brand img{width:68px;height:68px;border-radius:17px}.search .desc{font-size:36px;line-height:1.4;letter-spacing:-.8px}.search .note{font-size:27px;max-width:790px;letter-spacing:-.3px;margin-top:45px}.search .front{width:445px;left:1120px;top:150px;z-index:2;transform:rotate(-5deg);border-width:7px;border-radius:60px}.search .back{width:400px;left:1450px;top:330px;z-index:1;transform:rotate(6deg);border-width:7px;border-radius:55px}.orb{position:absolute;border:2px solid #d4cee238;border-radius:50%;width:1600px;height:1600px;left:2050px;top:100px}.search .orb{width:1100px;height:1100px;left:920px;top:130px}
'''
for lang,c in copy.items():
 for placement in ('header','search'):
  title = c['heading'] if placement=='header' else c['search']
  out = f'''<!doctype html><html lang="{'ru' if lang=='ru' else 'en'}"><meta charset="utf-8"><title>{placement} {lang}</title><style>{css}</style><main class="{placement}"><div class="orb"></div><section class="copy"><div class="brand"><img src="../../../health-sync/Assets.xcassets/AppIcon.appiconset/AppIcon.png" alt="">Sync for Health dash</div><h1>{title}</h1><div class="desc">{c['desc']}</div><div class="note">{c['note']}</div></section><div class="phone back"><img src="../screenshots/en/dark/store-en-dark-04-trends.png" alt="Actual Trends screen using synthetic records"></div><div class="phone front"><img src="../screenshots/en/light/store-en-light-02-sleep.png" alt="Actual Sleep screen using synthetic records"></div></main></html>'''
  (root/f'{placement}-{lang}.html').write_text(out)
print('Created four deterministic HTML/CSS layouts from the app icon and actual synthetic-data screenshots.')

# Universal assets keep the 21:9 composition centered for product-page cropping.
extra = '<style>html,body{width:5244px;height:2950px;overflow:hidden}.canvas{position:relative;width:5244px;height:2950px;background:radial-gradient(ellipse at 91% 75%,#e7e0f4 0%,transparent 48%),#fcfaf7}main.header{background:transparent;position:absolute;top:352px;left:0;transform:scale(1.365625);transform-origin:top left}</style>'
for locale in copy:
    source = (root / f'header-{locale}.html').read_text()
    source = source.replace('<main class="header">', extra + '<div class="canvas"><main class="header">').replace('</main></html>', '</main></div></html>')
    (root / f'header-universal-{locale}.html').write_text(source)
