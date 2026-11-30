use std::fmt::Write;

pub fn table<const N: usize>(
    headers: [&str; N],
    rows: impl IntoIterator<Item = [String; N]>,
) -> String {
    let rows: Vec<_> = rows.into_iter().collect();
    let widths: [usize; N] = std::array::from_fn(|column| {
        rows.iter()
            .map(|row| row[column].chars().count())
            .chain([headers[column].chars().count()])
            .max()
            .unwrap_or(0)
    });
    let mut output = String::new();
    for row in std::iter::once(headers.map(String::from)).chain(rows) {
        for (column, cell) in row.iter().enumerate() {
            write!(output, "| {cell:<width$} ", width = widths[column]).unwrap();
        }
        output.push_str("|\n");
    }
    output
}

pub fn fields(rows: impl IntoIterator<Item = (&'static str, String)>) -> String {
    table(
        ["Field", "Value"],
        rows.into_iter().map(|(name, value)| [name.into(), value]),
    )
}
