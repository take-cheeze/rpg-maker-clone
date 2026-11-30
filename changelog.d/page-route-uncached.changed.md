- **Map events** no longer keep a decoded copy of every move route their pages
  were on: the route is read from the page's bytes when a page is entered, so
  the pages an event has been on this visit hold only their own bytes. On a map
  whose events keep switching pages this was most of the live heap on the Wio
  Terminal.
