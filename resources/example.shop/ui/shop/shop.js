// The page of example.shop. It talks to the server resource through the UI bridge:
//   msix.request('example.shop.catalog')                 -> {name, currency, cash, items}
//   msix.request('example.shop.buy', {item, quantity})   -> {total, balance}, or rejects with {code, message}
//   msix.on('example.shop.purchased', listener)          -> sent by the resource after a purchase
// The page never decides prices or who is buying: the server does, from the player's connection.
const $ = (id) => document.getElementById(id);
const money = (cents, currency) => new Intl.NumberFormat(undefined, { style: 'currency', currency }).format(cents / 100);
const messages = {
  insufficient_funds: 'Not enough cash.',
  daily_limit: "You reached today's limit.",
  out_of_stock: 'Sold out.',
  capacity: 'Your inventory is full.',
  no_character: 'Choose a character first.',
};
let currency = 'USD';

function render(catalog) {
  currency = catalog.currency;
  $('name').textContent = catalog.name;
  $('cash').textContent = money(catalog.cash, currency);
  const list = $('items');
  list.replaceChildren();
  // An empty list may arrive as {} on servers without msix.json.array: accept both.
  for (const item of Array.isArray(catalog.items) ? catalog.items : []) {
    const row = document.createElement('li');
    const label = document.createElement('span');
    label.textContent = `${item.label}  ${money(item.price, currency)}`;
    const button = document.createElement('button');
    button.type = 'button';
    button.textContent = item.stock === 0 ? 'Sold out' : 'Buy';
    button.disabled = item.stock === 0;
    button.addEventListener('click', () => buy(item.id));
    row.append(label, button);
    list.append(row);
  }
}

async function refresh() {
  try {
    render(await msix.request('example.shop.catalog', {}));
  } catch (e) {
    $('status').textContent = e.code === 'unknown_method' ? 'This server does not run example.shop.' : `Error: ${e.code || e.message}`;
  }
}

async function buy(item) {
  $('status').textContent = '';
  try {
    const r = await msix.request('example.shop.buy', { item, quantity: 1 });
    $('cash').textContent = money(r.balance, currency);
  } catch (e) {
    $('status').textContent = messages[e.code] || `Refused: ${e.code || e.message}`;
  }
}

msix.on('example.shop.purchased', (p) => {
  $('status').textContent = `Bought ${p.quantity} × ${p.label} for ${money(p.total, currency)}.`;
});
$('close').addEventListener('click', () => msix.ui.close());
refresh();
