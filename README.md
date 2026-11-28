## Тема проекта: "База данных телеметрии и мониторинга состояния распределенной сети платежных терминалов"

Проект по курсу "Базы данных" Физтех. В базе хранятся данные о платежных терминалах, торговых точках, городах, банках-эквайерах, производителях, моделях и версиях прошивок, а также сеансы связи, срезы телеметрии, правила порогового контроля и тревожные события.
___
### Состав команды (СевГУ):
###### – Гамаюнов Максим @sudo_ai
###### – Кравцов Глеб @Zahwat
###### – Луцишин Богдан @lobodyara
___
## Структура репозитория

- `schemas/`
  - `conceptual_schema.png` - концептуальная модель (12 сущностей)
  - `logical_schema.png` - логическая модель (ключи PK/FK и связи между атрибутами)
  - `physical_schema.pdf` - физическая модель для PostgreSQL (12 таблиц с типами данных, ограничениями и единицами измерения)
- `data/`
  - `city.csv` (55 строк)
  - `merchant.csv` (89 строк)
  - `vendor.csv` (52 строки)
  - `terminal_model.csv` (56 строк)
  - `firmware_version.csv` (64 строки)
  - `acquire_bank.csv` (52 строки)
  - `payment_terminal.csv` (150 строк)
  - `network_operator.csv` (52 строки)
  - `telemetry_session.csv` (450 строк)
  - `metric_reading.csv` (480 строк)
  - `metric_rule.csv` (52 строки)
  - `metric_alert.csv` (647 строк)
- `base_part/`
  - `create_and_fill.sql` - создание схемы `terminal_monitoring`, 12 таблиц и заполнение их данными
  - `select_queries.sql` - 10 SELECT-запросов к БД (JOIN, подзапросы, CTE, оконные функции)

## Запуск в PostgreSQL

```bash
psql -d postgres -f base_part/create_and_fill.sql
psql -d postgres -f base_part/select_queries.sql
```