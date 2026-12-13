TScompany 3.1.0
===============

ФАЙЛЫ БАЗЫ (выполнять в SQL Editor по порядку)

  Проект TScompany (tknqsggjidearkzjgiuo):
    1. supabase.sql            — базовая схема (аккаунты, призы, плюсы)
    2. supabase_grants.sql     — роли создателя, выдача, журнал
    3. supabase_signal.sql     — очередь сигналов для бота (нужно расширение http)
    4. select ts_bootstrap_creator('tscompany', 'ВАШ_ПАРОЛЬ');
    5. select encode(gen_random_bytes(24), 'hex');   -- скопируйте результат
       select ts_set_quik_secret('ВАШ_СЕКРЕТ');

  Проект Quik (tdzumkljkyihugzidiui):
    1. quik_update_v39_bot.sql — бот «tscompany», галочка, личные каналы
    2. select bot_set_secret('ТОТ_ЖЕ_СЕКРЕТ');

САЙТ
  Загрузите все файлы архива в корень GitHub Pages (без папок).
  Панель выдачи и журнал сигналов видны только создателю.

КАК РАБОТАЕТ СИГНАЛ
  Создатель выдаёт plus points, роллы или приз → запись в ts_signals.
  Plus points зачисляются через 1 час (статус pending), роллы и призы — сразу.
  Очередь отправляется, когда кто-то из пользователей открывает сайт.
  Создатель может отменить сигнал до отправки.

ЧТО ВИДИТ ПОЛЬЗОВАТЕЛЬ В QUIK
  Бот «tscompany» (с галочкой) пишет в личный канал «TScompany» каждому.
