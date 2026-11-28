CREATE DATAFLOW inspect_cells FROM QUEUE jobs AS request AS BEGIN
  BEGIN ATOMIC
    LET selected = SELECT CELLS (payload) FROM items;
    LET code = CELL_FIELD(selected.payload, 'code');
    PRODUCE INTO states VALUES (CELL_STATE(code));
    IF request.extract THEN
      IF request.strict THEN
        PRODUCE INTO numbers VALUES (CELL_VALUE(code));
      ELSE
        PRODUCE INTO numbers VALUES (CELL_NULLABLE(code));
      END IF;
    END IF;
  END;
END;
