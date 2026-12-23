# Charts

{{app}} draws charts itself, on this computer. A chart is always drawn from a result that DuckDB computed, so the numbers in the chart are the numbers in the table.

## Showing a chart {#show}

Click {{ui:Chart}} above a result, in Ask or in the SQL editor, to see the result as a chart; click it again to go back to the table. {{app}} picks the kind of chart from the columns: bars for a number per category, a line for a number over time, points for two numbers.

In Ask you can also ask for a chart in words, and say which kind you want.

## What can be drawn {#limits}

A chart needs a column of numbers and something to plot them against; the {{ui:Chart}} button is only there when the result can be drawn. A chart uses up to {{chart.rows}} rows. If your result has more, group the numbers first, for example by month or by category, and chart that.
