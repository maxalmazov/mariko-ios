# Design notes

Visual problems found while running the app through its screens on simulators of a small (iPhone SE, 375 × 667 pt) and a large iPhone.
Nothing here breaks a function. The pictures show version 1.0.25; the last column tells what the redesign (docs/design.md) has solved.

| # | Where | What | Picture | State |
| --- | --- | --- | --- | --- |
| 1 | Timeline without subtitles | Two hints are drawn over each other in the subtitle lane: "Субтитров пока нет · нажмите, чтобы создать" and "Субтитров нет — откройте «Субтитры»". Neither can be read. | ![](design-notes/timeline-hints.jpg) | solved: one hint, "Нет субтитров · создать" |
| 2 | "Другие действия" | Long names break in the middle of a word: "Приближен-ие", "Стабилизац-ия"; "Убрать слова-паразиты" is cut. The same in "Все субтитры": "Расшифровк-а". | ![](design-notes/action-names.jpg) | solved: three columns when a word does not fit; the long names have become shorter ("Слова-паразиты", "Монтаж по тексту") |
| 3 | Short messages | A message lies over the buttons of the open panel for a few seconds ("Вырезано кусков…", "Готово: строк…", the hint of a new window). | ![](design-notes/message-over-buttons.jpg) | solved: messages are at the top of the video |
| 4 | Transcript | The buttons "Воспроизвести" and "Убрать выделенное" are cut to "Воспрои…" and "Убрать в…". | ![](design-notes/transcript-buttons.jpg) | solved: one button with the number of words and seconds |
| 5 | Found pauses | The title is cut to "Найденные…". | ![](design-notes/pauses-title.jpg) | solved: the window has its own title row |
| 6 | Finished video | The text of "Поделиться или сохранить в «Файлы»" touches both edges of the button. | ![](design-notes/share-button.jpg) | solved: the text takes two lines when needed |
| 7 | Subtitle timing | The step buttons show "−0,1…" and "+0,1…". | ![](design-notes/timing-buttons.jpg) | solved |
| 8 | New title | A title is added at the playhead, where its appearance only begins, so nothing is seen on the video until it is played or moved. | ![](design-notes/new-title.jpg) | solved: a selected title is shown whole while the video is paused |
| 9 | Small iPhone | With a panel open the video is about 185 × 104 pt (a vertical one 58 pt wide), and the panel shows about 130 pt of its content. | ![](design-notes/small-preview.jpg) | solved: other lanes are folded and the panel folds down to its title; "Расположение" and the other tools of focus mode leave at least 60 % of the screen to the picture |
| 10 | Top bar and controls | The project name is cut to "Проект 24…", and the format button to "Формат:…", so the chosen format is not seen. | ![](design-notes/small-preview.jpg) | solved: the name takes two lines, the chip shows only the format |
| 11 | Tool tabs | On a small iPhone "Текст" and "Фильтры" are outside the screen; only a dot of the next tab hints that the row scrolls. | ![](design-notes/timeline-hints.jpg) | solved: five equal tabs |
