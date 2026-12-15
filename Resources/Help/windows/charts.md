# Charts

{{app}} draws charts itself, on this computer. A chart is always drawn from a result of DuckDB's, so the numbers in it are the numbers in the table.

## Showing a chart {#show}

{{ui:Chart}} over a result, in Ask and in the SQL editor, shows the result as a chart, and shows the table again. The app chooses the kind of chart from the columns: bars for a number by a category, a line for a number over time, points for two numbers.

In Ask you can also ask for a chart in words, and say what kind.

## What can be drawn {#limits}

A chart needs a column of numbers and something to set them against; {{ui:Chart}} is there only when a chart fits the result. A chart is drawn from up to {{chart.rows}} rows. For more, ask for the numbers grouped, by month or by category, and chart that.
