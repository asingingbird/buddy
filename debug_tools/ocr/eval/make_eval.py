"""Generates the OCR evaluation set: images with known text (design §7).

    python3 make_eval.py OUT_DIR

Writes the images and OUT_DIR/truth.json ({image: [line, ...]}). Every image
is synthetic, so nothing private is ever committed or needed. Needs Pillow,
numpy, DejaVu fonts and Noto Sans CJK (Ubuntu: fonts-dejavu-core,
fonts-noto-cjk).
"""
import json
import os
import sys

import numpy as np
from PIL import Image, ImageDraw, ImageFilter, ImageFont

OUT = sys.argv[1]
os.makedirs(OUT, exist_ok=True)


def _font(*paths):
    for p in paths:
        if os.path.exists(p):
            return p
    sys.exit(f'missing font: {paths[0]}')


SANS = _font('/usr/share/fonts/truetype/dejavu/DejaVuSans.ttf')
SERIF = _font('/usr/share/fonts/truetype/dejavu/DejaVuSerif.ttf')
CJK = _font('/usr/share/fonts/opentype/noto/NotoSansCJK-Regular.ttc',
            '/usr/share/fonts/noto-cjk/NotoSansCJK-Regular.ttc')

EN = ['Settings were saved successfully', 'Your order will arrive on Tuesday',
      'Tap here to change the language', 'Free shipping on orders over 50 dollars',
      'The meeting moved to 3:30 PM in room B', 'Download the latest version now',
      'Please enter a valid email address', 'Battery saver turns on at 20 percent',
      'Opening hours: 9:00 - 18:00 daily', 'Keep this receipt for your records',
      'Price includes tax and service charge', 'Children under 12 travel free',
      'Do not leave bags unattended', 'Next stop: Central Station',
      'Scan the QR code to pay', 'Wi-Fi password: guest2024']
ZH = ['设置已成功保存', '您的订单将于周二送达', '点击这里更改语言', '满五十元免运费', '会议改到下午三点半',
      '请输入有效的电子邮件地址', '营业时间每天九点到六点', '请保留本收据', '价格已包含税费和服务费',
      '十二岁以下儿童免费乘车', '请勿将行李无人看管', '下一站中央车站', '扫码支付']
JA = ['設定が保存されました', 'ご注文は火曜日に届きます', 'ここをタップして言語を変更', '五十ドル以上で送料無料',
      '会議は午後三時半に変更されました', '有効なメールアドレスを入力してください', '営業時間は毎日九時から六時まで',
      'このレシートを保管してください', '次は中央駅です', 'コードをスキャンして支払う']
KO = ['설정이 저장되었습니다', '주문하신 상품은 화요일에 도착합니다', '여기를 눌러 언어를 변경하세요',
      '오십 달러 이상 무료 배송', '회의가 오후 세 시 반으로 변경되었습니다', '유효한 이메일 주소를 입력하세요',
      '영업시간은 매일 아홉 시부터 여섯 시까지', '이 영수증을 보관하세요', '다음 역은 중앙역입니다']
PAGE = ['The museum opens at nine every morning', 'Tickets are sold at the front desk only',
        'Please keep your bag with you at all times', 'Photography without flash is allowed here',
        'The cafe on the second floor closes at five', 'Guided tours leave from the main hall hourly']
truth = {}


def save(name, image, lines, quality=None):
    file = f'{name}.jpg' if quality else f'{name}.png'
    image.convert('RGB').save(os.path.join(OUT, file), **({'quality': quality} if quality else {}))
    truth[file] = lines


def text_page(lines, font, size, width, fg=(25, 25, 25), bg=(255, 255, 255), gap=1.9, x=40):
    height = 40 + int(size * gap) * len(lines) + 40
    image = Image.new('RGB', (width, height), bg)
    draw = ImageDraw.Draw(image)
    f = ImageFont.truetype(font, size)
    for i, line in enumerate(lines):
        draw.text((x, 40 + int(size * gap) * i), line, font=f, fill=fg)
    return image


def noisy(image, sigma, seed):
    a = np.asarray(image).astype(np.float32)
    a += np.random.default_rng(seed).normal(0, sigma, a.shape)
    return Image.fromarray(np.clip(a, 0, 255).astype(np.uint8))


def padded(image, pad, fill=(255, 255, 255)):
    out = Image.new('RGB', (image.width + 2 * pad, image.height + 2 * pad), fill)
    out.paste(image, (pad, pad))
    return out


def rotated(image, degrees, fill=(255, 255, 255)):
    return padded(image, 300, fill).rotate(-degrees, resample=Image.BICUBIC, expand=True, fillcolor=fill)


def keystone(image, amount):
    """A page photographed from below: its top edge farther away."""
    p = padded(image, 300)
    w, h = p.size
    # Maps output corners to input corners (top-left, bottom-left, bottom-right, top-right).
    quad = (0, 0, w * amount, h, w * (1 - amount), h, w, 0)
    return p.transform((w, h), Image.QUAD, quad, resample=Image.BICUBIC, fillcolor=(255, 255, 255))


# Screenshots: three scripts, three sizes, and a serif face.
for size in (13, 16, 22):
    save(f'screen_en_{size}px', text_page(EN, SANS, size, 900), EN)
    save(f'screen_zh_{size}px', text_page(ZH, CJK, size, 700), ZH)
    save(f'screen_ja_{size}px', text_page(JA, CJK, size, 900), JA)
save('screen_en_serif_18px', text_page(EN, SERIF, 18, 900), EN)

# Photos: paper, noise, JPEG, a slight tilt.
for tilt in (0, 1.5):
    page = text_page(EN, SANS, 70, 2600, bg=(243, 238, 228), x=150)
    save(f'photo_en_tilt{tilt}', noisy(rotated(page, tilt, (120, 110, 100)), 7, 1), EN, quality=85)
    page = text_page(ZH, CJK, 80, 2000, bg=(243, 238, 228), x=150, gap=1.7)
    save(f'photo_zh_tilt{tilt}', noisy(rotated(page, tilt, (120, 110, 100)), 7, 2), ZH, quality=85)

# Hard cases.
save('hard_en_11px', text_page(EN, SANS, 11, 700, fg=(40, 40, 40)), EN)
save('hard_zh_11px', text_page(ZH, CJK, 11, 500, fg=(40, 40, 40)), ZH)
save('hard_en_light_grey', text_page(EN, SANS, 15, 800, fg=(165, 165, 170)), EN)
save('hard_en_on_blue', text_page(EN, SANS, 15, 800, fg=(255, 255, 255), bg=(40, 90, 200)), EN)
save('hard_zh_on_orange', text_page(ZH, CJK, 15, 600, fg=(255, 255, 255), bg=(230, 120, 40)), ZH)
save('hard_en_blurred', text_page(EN, SANS, 40, 1700, bg=(240, 236, 226)).filter(ImageFilter.GaussianBlur(2.2)), EN, quality=60)
save('hard_zh_blurred', text_page(ZH, CJK, 44, 1300, bg=(240, 236, 226)).filter(ImageFilter.GaussianBlur(2.2)), ZH, quality=60)
low = text_page(EN, SANS, 48, 1900, bg=(235, 235, 235))
save('hard_en_low_res', low.resize((low.width // 3, low.height // 3), Image.BILINEAR), EN, quality=35)
save('hard_en_noisy', noisy(text_page(EN, SANS, 36, 1600, bg=(230, 225, 215)), 22, 3), EN, quality=70)

# Tilt and turns: a page of long lines.
page = text_page(PAGE, SANS, 44, 1400, gap=2.7, x=80)
for degrees in (1, 2, 3, 6, 10, 15, 25, 45):
    save(f'tilt_en_{degrees}deg', rotated(page, degrees), PAGE)
for degrees in (90, 180, 270):
    save(f'turn_en_{degrees}deg', padded(page, 40).rotate(-degrees, expand=True), PAGE)
save('keystone_en_light', keystone(page, 0.08), PAGE)
save('keystone_en_strong', keystone(page, 0.18), PAGE)
save('keystone_en_tilt6', rotated(keystone(page, 0.12), 6), PAGE)
labels = ['Exit', 'Platform 2', 'Tickets', 'Toilets', 'Lost and found', 'Taxi']
board = Image.new('RGB', (1600, 1000), (250, 250, 250))
draw = ImageDraw.Draw(board)
font = ImageFont.truetype(SANS, 40)
for i, label in enumerate(labels):
    draw.text((120 + (i % 3) * 480, 200 + (i // 3) * 400), label, font=font, fill=(20, 20, 20))
for degrees in (6, 10, 15):
    save(f'tilt_labels_{degrees}deg', rotated(board, degrees), labels)

# Small text in big photos: the same lines, the same 14 px, larger canvases.
for w, h, x, y in ((4000, 3000, 400, 1200), (2000, 1500, 200, 600), (1000, 750, 60, 300)):
    image = Image.new('RGB', (w, h), (255, 255, 255))
    draw = ImageDraw.Draw(image)
    font = ImageFont.truetype(SANS, 14)
    for i, line in enumerate(PAGE[:4]):
        draw.text((x, y + i * 24), line, font=font, fill=(20, 20, 20))
    save(f'small_en_14px_{w}x{h}', image, PAGE[:4])

# Small text over most of a 12 MP photo: more than one detection tile.
image = Image.new('RGB', (4000, 3000), (255, 255, 255))
draw = ImageDraw.Draw(image)
font = ImageFont.truetype(SANS, 14)
lines = []
for c, x in enumerate((300, 1500, 2700)):
    for i in range(30):
        line = PAGE[(i + c) % len(PAGE)] + f' ({c + 1}.{i + 1})'
        draw.text((x, 500 + i * 60), line, font=font, fill=(20, 20, 20))
        lines.append(line)
save('small_en_14px_page_4000x3000', image, lines)

# Columns and table cells close together.
left = ['Our kitchen opens at noon', 'Lunch is served until three', 'Dinner starts at six sharp']
right = ['Parking is free for guests', 'Ask staff for a high chair', 'Dogs are welcome outside']
font = ImageFont.truetype(SANS, 24)
for gutter in (24, 48):
    image = Image.new('RGB', (1400, 260), (255, 255, 255))
    draw = ImageDraw.Draw(image)
    width = max(font.getlength(s) for s in left)
    for i in range(3):
        draw.text((80, 40 + i * 60), left[i], font=font, fill=(20, 20, 20))
        draw.text((80 + width + gutter, 40 + i * 60), right[i], font=font, fill=(20, 20, 20))
    save(f'columns_en_gutter{gutter}', image, left + right)
rows = [['Coffee', '2', '$3.50'], ['Green tea', '1', '$2.80'], ['Croissant', '3', '$9.00'], ['Orange juice', '1', '$4.20']]
for gap in (24, 48):
    image = Image.new('RGB', (1000, 320), (255, 255, 255))
    draw = ImageDraw.Draw(image)
    widths = [max(font.getlength(r[c]) for r in rows) for c in range(3)]
    for i, row in enumerate(rows):
        x = 80
        for c, cell in enumerate(row):
            draw.text((x, 40 + i * 60), cell, font=font, fill=(20, 20, 20))
            x += widths[c] + gap
    save(f'table_en_gap{gap}', image, [cell for row in rows for cell in row])

# Vertical CJK: columns read top to bottom, right to left.
for name, lines in (('zh', ZH[:5]), ('ja', JA[:5])):
    size = 36
    font = ImageFont.truetype(CJK, size)
    tallest = max(len(s) for s in lines)
    image = Image.new('RGB', (80 + len(lines) * 70, 80 + tallest * (size + 6)), (255, 255, 255))
    draw = ImageDraw.Draw(image)
    for i, line in enumerate(lines):
        x = image.width - 80 - i * 70
        for j, ch in enumerate(line):
            draw.text((x, 40 + j * (size + 6)), ch, font=font, fill=(20, 20, 20))
    save(f'vertical_{name}', image, lines)

# Korean.
for size in (16, 22):
    save(f'korean_screen_{size}px', text_page(KO, CJK, size, 900), KO)
save('korean_photo', noisy(text_page(KO, CJK, 64, 2200, bg=(243, 238, 228), x=150), 7, 4), KO, quality=85)

# Dense small text in big pictures: 14 px lines at 1.5 to 1.7 line spacing,
# which a detector shrinking the picture 4x can join into one block (design
# §5.6). A 4K screenshot in two scripts, a photographed page, and the page
# tilted 2 degrees.
def dense(lines, font, size, pitch, canvas, at, bg=(255, 255, 255)):
    image = Image.new('RGB', canvas, bg)
    draw = ImageDraw.Draw(image)
    f = ImageFont.truetype(font, size)
    for i, line in enumerate(lines):
        draw.text((at[0], at[1] + i * pitch), line, font=f, fill=(25, 25, 25))
    return image


save('dense_en_14px_3840x2160', dense(EN, SANS, 14, 21, (3840, 2160), (300, 400)), EN)
save('dense_zh_14px_3840x2160', dense(ZH, CJK, 14, 21, (3840, 2160), (300, 400)), ZH)
DENSE = [PAGE[i % len(PAGE)] + f' ({i + 1})' for i in range(30)]
dense_page = dense(DENSE, SANS, 14, 24, (4000, 3000), (600, 800), bg=(243, 238, 228))
save('dense_en_14px_photo_4000x3000', noisy(dense_page, 6, 5), DENSE, quality=85)
tilted_page = dense(DENSE[:16], SANS, 14, 24, (3400, 2600), (600, 800), bg=(243, 238, 228))
save('dense_en_14px_photo_tilt2', rotated(tilted_page, 2, (243, 238, 228)), DENSE[:16], quality=85)

with open(os.path.join(OUT, 'truth.json'), 'w', encoding='utf-8') as f:
    json.dump(truth, f, ensure_ascii=False, indent=0)
print(f'{len(truth)} images in {OUT}')
