- **RPG2000/2003** Reading an LCF table or an event's command parameters no
  longer makes a throwaway `Range` and row Array for each table, which cut
  about 500 short-lived objects from loading a map with 240 events.
