===== DESIGN SPEC (identical for Android and iOS) =====
Units: dp on Android, pt on iOS. Colours of the 6 themes, fonts (Onest, Unbounded) and icons stay as they are now.

1. BUTTONS. The whole app uses only these kinds, each made by one shared component. No screen draws its own button, sets its own size or uses a default system button, except in system windows (pickers, sharing, permissions).
- Primary: brand gradient, capsule, height 52, semibold 15. At most one per panel or window: its main action.
- Secondary: surface2, capsule, height 46, text 15, optional icon 20 on the left.
- Danger: like Secondary, or like an action tile, with text and icon in the danger colour. Used for every delete and remove.
- Action tile: surface2, radius 14, minimum height 64, icon 22 above, label 12 in up to 2 lines, gap 6. Four equal columns. If one word of any label in the group does not fit, the whole group uses three columns. Never break a word, never shrink or cut the text.
- Choice chip: surface2, capsule, height 40, text 14. Selected: accent fill.
- Segmented control: height 48, radius 16, for 2-4 equal choices.
- Icon button: icon 24. Text button: accent, semibold 15, only in dialogs.
- States everywhere the same: selected tile = accent at 20 % with a 2 wide accent border; disabled = 40 % opacity; pressed = 60 % opacity. Touch area at least 48 on Android and 44 on iOS, even if the button looks smaller.
- Text on accent and gradient: white if the contrast with the accent is at least 3:1, otherwise the background colour of the theme.
- The same action has the same name, icon, colour and kind of button everywhere: panel, "Другие действия", dialogs, project list, settings.
- Switches and sliders: accent track, white thumb, value on the right in semibold 13.
- Cards radius 16, windows and panels radius 24, side padding 14, gap 8. Text sizes: window title 20, panel title 16, body 15, secondary 13, caption 11. Nothing smaller than 11.

2. MAIN SCREEN, from top to bottom
- Top bar, height 56: logo, project name with a small arrow, undo, redo, settings, export (accent). The name is semibold 15 in up to 2 lines. No other buttons: the 480p check is only in the export window.
- Video. Then the controls, height 46: time "0:02,5 / 0:18", play in the middle, on the right the timeline view button (ic_list) and the format chip. The chip shows only "Авто", "9:16", "16:9", "1:1" or "4:5" and is never cut; a screen reader says "Формат кадра" and the value.
- The large round play button over the video is shown only when no panel is open and nothing is selected. It never covers an object that is being edited. A tap on the empty video still plays and pauses.
- Handle, timeline, panel, tabs. Nothing else, no second gear.
- With an open panel on a screen shorter than 700, lanes without the selected object are folded for that time, so the video keeps at least 150 in height. The user's own folding setting does not change.

3. TABS. Five, always at the bottom, equal width, icon 26 (22 with an open panel), label 12, one size, never cut: Видео (ic_video), Субтитры (ic_text), Звук (ic_music), Слои (ic_layers), Фильтры (ic_filter).
- Open tab: accent icon, semibold label, accent background at 16 %, a bar 18 x 3 under the label. A second tap closes the panel. The tabs hide only while typing and in the modes of section 11.
- New icon ic_layers, 24 x 24, stroke 2, round joins: "M12 3L21 8L12 13L3 8Z", "M3 12L12 17L21 12", "M3 16L12 21L21 16".

4. PANEL
- Header, height 44: a small handle at the top edge (11.5), title on the left, accent check mark on the right, a thin line under it. An inner page (speed, sticker library and so on) has a back arrow before its title.
- One height for all tabs: 38 % of the screen; 46 % with the compact timeline, 28 % with the large one. The content scrolls.
- Order inside: what is selected (one line, 13), action tiles, settings of the chosen action, hint. Section labels: capitals, semibold 11.

5. LAYERS ("Слои") replaces the tabs Наложение, Текст, Стикеры.
- Nothing selected: three action tiles "Видео поверх" (ic_overlay), "Текст" (ic_title), "Стикер" (ic_sticker); below, one list of all layers by start time: icon, name or small picture, time from-to. A tap selects the layer and moves the playhead into it. An empty list shows one line of help.
- Layer selected, from the list, the video or the timeline: the header shows the back arrow (to the list) and "Видео поверх", "Текст" or "Стикер"; then its actions and settings. For text the field comes first.
- "Стикер" opens the library as an inner page. A new layer is selected at once. After deleting a layer the list is shown.

6. ACTIONS. Order is fixed. The last tile is always three dots without a label (screen reader: "Другие действия"); it opens a window with titled groups of action tiles.
- Video part: Разрезать, Скорость, Громкость, Кадр, Фильтры, Копия, Удалить | Картинка: Приближение, Коррекция, Маска, Стабилизация, Следить за лицом, Фон | Речь: Вырезать паузы, Слова-паразиты, Монтаж по тексту, Проверить звук | Порядок: Левее, Правее, Стоп-кадр, Переход
- Photo part: Разрезать, Фото, Кадр, Фильтры, Копия, Удалить | Картинка: Коррекция, Маска, Фон | Порядок: Левее, Правее, Переход
- Music: Разрезать, Начать здесь, Копия, Громкость, Удалить | Звук: Обработка, Появление и затухание, Точки громкости, Тише под речью | Видео и речь: Повтор и звук, Субтитры дорожки
- Voice: as music, without Тише под речью
- Video on top: Разрезать, Начать здесь, Копия, Вид, Удалить | Картинка: Фильтры, Коррекция, Маска, Хромакей, Кадр | Время: Скорость, Обрезка, Движение | Звук: Громкость
- Sticker: Начать здесь, Копия, Вид, Удалить | Время: Закончить здесь, Движение
- Text: Начать здесь, Копия, Текст, Удалить | Вид: Вид, Появление | Время: Закончить здесь, Движение
- Subtitle: Добавить, Разрезать, Склеить, Удалить | Текст: Все субтитры, Весь текст, Монтаж по тексту, Сдвиг подсветки | Файл: Загрузить .srt, Сохранить .srt | Речь: Распознать заново, Удалить все
- Speed and volume tiles show the value: "Скорость 1×", "Громкость 100%".
- Actions that do not apply now are dimmed, not hidden. An action that one platform lacks is left out there and named in the report ("Фон" and the transition "Наплыв" exist only on iOS for now; do not port them). "Автозум" is inside Приближение.
- Icons are those of Actions.java on Android; zoom uses ic_add.

7. NAMES. The same words in tiles, titles, messages, guide and tour: Коррекция (not Цвет), Следить за лицом (not Авто-кадр 9:16), Левее and Правее (not Влево and Вправо), Разрезать (not Разбить), Склеить (not Слить), Монтаж по тексту (not Расшифровка), Слова-паразиты, Прилипание к краям, Точная настройка, Тише под речью, Волна звука, Доли музыки. No word "Ещё" on buttons.

8. TIMELINE
- Colours: subtitle 3C4A7A, video on top 7B4DFF, sticker FF8A1F, text 3A7BD5, music 1F7A6B, voice E5484D, speech 3DDC84, pause FFA23A, filler word FFE600. Selected: accent border.
- An empty lane shows exactly one hint, which can be tapped: "Нет субтитров · создать", "Нет звука · добавить". Empty layer lanes are not shown.
- Window "Вид таймлайна", switches in this order: size (Компактный, Обычный, Крупный); Волна звука; Речь; Паузы, with a slider for the shortest pause; Слова-паразиты; Доли музыки; Прилипание к краям; Свернуть дорожки: Видео поверх, Стикеры, Текст, Музыка и голос.

9. MESSAGES. One shared component: surface2 capsule, text 14, up to 2 lines, centred at the top of the video, about 3 seconds, does not catch touches, read by the screen reader. In a window it is at the top of the window. It never covers a button. Errors that need a decision use a dialog.

10. WINDOWS. The same title row in all: title, close button on the right; main action at the bottom as the Primary button.
- Export, in this order: Готовые наборы, Качество, Кадров в секунду, Формат кадра, Сжатие, Кодек, Субтитры, size of the file, "Быстрая проверка в 480p" (Secondary), "Сохранить видео" (Primary).
- Settings sections: Распознавание речи, Экспорт видео, Оформление приложения, Стиль субтитров, Память и проект, О приложении. Things that only one platform has stay inside the closest section.
- Project list, cut review, sound check, transcript: the same order of elements and the same buttons on both platforms.

11. SHOW ONLY WHAT IS NEEDED NOW. The screen is small, so everything that does not help with the current task steps aside, and the video gets the space. Three modes, made by one shared component each; no tool builds its own.

11.1 ADJUST MODE: a tool with sliders or choices (Скорость, Громкость, Коррекция, filter strength, Вид, Появление, Движение, Обработка, Оформление of subtitles, font and colours of a title, blur of Фон and so on).
- The panel shows only this tool: header with back arrow, name and check mark, then its controls. Action tiles and tabs are gone. The panel is only as high as its content, at most 38 % of the screen. The timeline keeps only the lane of the edited object. The video takes the rest.
- While a finger holds a slider, everything except the video, this slider and its value fades to 10 %. It returns when the finger is lifted. Nothing changes its place during that.
- Compare: holding a finger on the video shows the picture without this effect, where the effect can be switched off.

11.2 FOCUS MODE: a tool that needs a finger on the picture. These are: picking the chroma key colour, Маска, Приближение, Кадр, and "Расположение" (11.5).
- Top bar, controls, timeline, panel and tabs disappear. The picture takes the whole width and at least 60 % of the screen height.
- Top row, height 48: close button on the left, name of the tool in the middle, accent check mark on the right. Close and the system Back restore the state from before; the check mark keeps the result as one undo step.
- Bottom bar, at most 25 % of the screen height: one short hint, then at most three controls. More settings are pages switched with chips, not a longer bar.
- Where the moment matters (picking a colour, Приближение, Движение) there is a thin time slider with play above the bottom bar.
- Two fingers enlarge the picture up to 8 times and move it; a chip "1:1" returns. This changes only the view, never the project. In Маска and Приближение two fingers already change the object, so the view is not enlarged there; for "Расположение" see 11.5.
- Only the edited object is bright. Subtitles, titles, stickers and windows that are not edited are hidden; there is no play button over the picture.
- Everything that must be touched on the picture has a touch area of at least 48 x 48. Handles stand outside the object if it is small.

11.3 PICKING THE CHROMA KEY COLOUR (the reason for this section: on a phone the window is about 37 x 65, smaller than a fingertip, and partly covered by the play button)
- "Взять цвет с видео" opens focus mode. It shows the frame of the window alone, as it was shot, fitted to the screen, not the small window inside the main video.
- Loupe: a circle of 96 above the finger with the pixels enlarged about 8 times, a cross in the centre and a ring in the picked colour. Near the top edge it goes beside or below the finger. It never leaves the screen.
- Lifting the finger does not finish. A marker stays at the place and can be dragged further, by a quarter of the finger's movement when the finger starts on the marker. The colour is the average of a few source pixels, as now.
- Bottom bar, page "Цвет": chips Зелёный, Синий, the picked colour as a swatch, and "Результат". Page "Результат": the window with the background removed on the main video, enlarged, with sliders Порог, Мягкость края, Убрать оттенок by pages.
- The check mark keeps the key, close returns the old one.

11.4 SMALL WINDOWS for a short choice (Формат кадра, transition, shape, speed preset, source of a video): they rise from the bottom, at most 40 % high, without dimming the video, and the video moves up so that the selected object stays visible. The choice is applied at once and seen on the video. A tap outside or a swipe down closes them. A window never opens over another window.

11.5 LARGE VIDEO FOR MOVING THINGS. The way of moving titles, subtitles, stickers and windows works well, but an open panel makes the video too small for it. This holds for every tab and every tool, not for single cases:
- "Развернуть": a round button with the icon ic_expand in the lower right corner of the video, touch area 48, shown whenever a panel is open. It opens "Расположение", a focus mode with the whole picture as large as the screen allows and everything visible at this moment: subtitles, titles, stickers and windows. New icon ic_expand, 24 x 24, stroke 2, round joins: "M4 9V4H9", "M20 9V4H15", "M4 15V20H9", "M20 15V20H15".
- In "Расположение" a tap selects an object, a drag moves it, two fingers change size and turn it, exactly as on the main screen. If an object is selected, a drag that starts on an empty place moves it too, so a small object need not be hit and the finger does not cover it. Two fingers always act on the selected object; without a selection they enlarge the view.
- Its top row has undo instead of close, the title and the check mark. Every gesture is applied at once and is its own undo step. The check mark and Back return to the same panel with the same object selected. The bottom bar has the thin time slider with play and the name of the selected object, nothing else.
- Folding the panel: the panel header has a small handle. A swipe down on the header, or a tap on the handle, folds the panel to its header alone (44), folds the timeline to the lane of the selected object, and the video takes the free space. A swipe up or a tap brings everything back. Tabs stay.
- When an object is selected by touching it on the video, the panel opens folded, because the user is going to move it. When it is selected on the timeline or in a list, the panel opens at its normal height. Tapping an action tile or a tab always opens it.
- The size of the video never changes during a gesture, because the object would run away from the finger. It changes only before or after. During a drag on the main screen, the tiles and controls over and under the video fade to 10 % and return when the finger is lifted.
- The object keeps its place in the picture through all changes of size: positions are fractions of the picture, as now.

11.6 Moving between modes takes 200 ms, without jumps of the picture; with reduced motion in the system there is no animation. Playhead, selection, scroll and timeline zoom are the same after returning. Screen readers get the new title and cannot reach hidden controls.

12. MAY DIFFER: system back gesture, photo and file pickers, sharing, permission windows, the form of the system switch, and text growing with the system font size on Android.
===== END OF DESIGN SPEC =====
