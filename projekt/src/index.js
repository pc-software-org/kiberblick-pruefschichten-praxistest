// Winziges Testprojekt: keine Abhängigkeiten.
function addiere(a, b) {
  return a + b;
}

if (process.argv.includes("--test")) {
  if (addiere(2, 3) !== 5) {
    console.error("Test fehlgeschlagen");
    process.exit(1);
  }
  console.log("Test bestanden");
} else {
  console.log(addiere(2, 3));
}

module.exports = { addiere };
