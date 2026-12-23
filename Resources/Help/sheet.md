# The sheet

The sheet shows a table as a spreadsheet: you scroll through all of its rows, change a value by typing over it, and put formulas into cells. What you do is written to the table at once, with SQL that {{app}} writes for you.

## Opening a table {#open}

Choose **Sheet** in the switch at the right end of the toolbar, or {{menu:View > Sheet}} ({{key:View > Sheet}}), and pick a table. While the sheet is up, a click on a table in the sidebar opens that one; from the other modes, right-click the table and choose {{ui:Open in Sheet}}. The table's name at the lower left lists the other tables.

Columns have letters, as in every spreadsheet, with the column's own name and type under them. Rows are numbered from 1. `B3` is the third row of the second column.

Views and tables of other systems can be looked at but not changed, and so can everything in a database that is open for reading only.

## Changing values {#values}

- Double-click a cell, or press Return, to change what is in it. Or select it and type: what you type replaces the value.
- Return enters the value and goes down, Tab goes to the right. Esc leaves the cell as it was.
- Delete empties the selected cells. An empty cell is `NULL` in the table.
- Type into the line under the last row to add a row, or click the + beside it. Use {{ui:+ Column}} after the last column to add a column.
- Right-click row numbers or a column's header for inserting, deleting, renaming and sorting. Sorting changes only what you see, not the table.

A value has to fit the type of its column. When it does not, nothing is written, the cell stays open and a line at the bottom says why.

Every change is written to the database when you enter it, together with the formulas that follow from it, or not at all; there is no Save. {{key:Edit > Undo}} takes back the last change, {{key:Edit > Redo}} does it again. Deleting a column cannot be undone, and {{app}} asks before it does it.

The list button at the lower right shows the statements that were run, and opens them in the SQL editor.

## Formulas {#formulas}

Text that starts with `=` is a formula: `=E2*F2`, `=SUM(E:E)`, `=IF(F2>10, "many", "few")`.

- While you type a formula, click a cell to put its name in, or drag over several. The cells a formula uses are outlined in the colours of their names.
- `E2:E10` is a range, `E:E` a whole column. `[price]` is the column by its name, and `[@price]` its value in the formula's own row.
- When a formula is filled into other rows, `E2` becomes `E3`, `E4` and so on. `$E$2` stays as it is.
- To fill a column, drag the small square at the corner of the selection down, or double-click it to go to the last row. {{app}} also fills with ⌘D (down) and ⌘R (to the right).
- When a value changes, every formula that uses it is calculated again.

The table keeps the results: other programs and your own queries see plain values. The formulas are kept by {{app}}, with the window. They are let go of when the table was changed elsewhere so that it is no longer clear which rows they belong to; the results stay.

A cell with a formula has a small mark in its corner. A red mark means that this cell could not be calculated; select it to read why.

## What formulas can do {#functions}

Formulas follow the usual spreadsheets, and DuckDB calculates them. A filled column is one statement, so a formula for a hundred thousand rows takes a moment and not minutes.

| For | Functions |
|---|---|
| Sums and statistics | `SUM`, `AVERAGE`, `COUNT`, `COUNTA`, `COUNTBLANK`, `COUNTUNIQUE`, `MIN`, `MAX`, `MEDIAN`, `MODE`, `STDEV`, `STDEV.S`, `STDEV.P`, `VAR`, `VAR.S`, `VAR.P`, `PRODUCT`, `SUMPRODUCT`, `SUMSQ`, `LARGE`, `SMALL`, `PERCENTILE`, `PERCENTILE.INC`, `QUARTILE`, `RANK` |
| Conditions | `IF`, `IFS`, `SWITCH`, `CHOOSE`, `AND`, `OR`, `XOR`, `NOT`, `IFERROR`, `IFNA`, `ISBLANK`, `ISERROR`, `ISNUMBER`, `SUMIF`, `SUMIFS`, `COUNTIF`, `COUNTIFS`, `AVERAGEIF`, `AVERAGEIFS`, `MINIFS`, `MAXIFS` |
| Looking up | `XLOOKUP`, `VLOOKUP`, `INDEX`, `MATCH`, `ROW`, `COLUMN`, `ROWS`, `COLUMNS` |
| Numbers | `ROUND`, `ROUNDUP`, `ROUNDDOWN`, `TRUNC`, `INT`, `CEILING`, `FLOOR`, `MROUND`, `ABS`, `SIGN`, `MOD`, `QUOTIENT`, `SQRT`, `POWER`, `EXP`, `LN`, `LOG`, `LOG10`, `PI`, `RAND`, `RANDBETWEEN`, `N` |
| Text | `CONCAT`, `CONCATENATE`, `TEXTJOIN`, `LEFT`, `RIGHT`, `MID`, `LEN`, `UPPER`, `LOWER`, `PROPER`, `TRIM`, `SUBSTITUTE`, `REPLACE`, `FIND`, `SEARCH`, `REPT`, `EXACT`, `VALUE`, `TEXT`, `CHAR`, `CODE` |
| Dates and times | `TODAY`, `NOW`, `DATE`, `DATEVALUE`, `YEAR`, `MONTH`, `DAY`, `HOUR`, `MINUTE`, `SECOND`, `WEEKDAY`, `WEEKNUM`, `ISOWEEKNUM`, `DAYS`, `DATEDIF`, `EDATE`, `EOMONTH` |

A few things are different from other spreadsheets, because the cells are a table:

- A cell that is empty makes a calculation with it empty: `=A1+B1` is empty when `B1` is. `SUM`, `AVERAGE` and the like skip empty cells.
- Dividing by zero gives an empty cell.
- A column has one type. The result of a formula is turned into it, so a formula that gives `2.5` in an `INTEGER` column gives 3.
- A formula reads the table it is in, and no other.
