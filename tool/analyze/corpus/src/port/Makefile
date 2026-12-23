include ../Makefile.global
own_flag_srv.o: CFLAGS += -DOWN_FLAG="1 + 1"
%_srv.o: %.c
	$(CC) $(CPPFLAGS) $(CFLAGS) -I../include -c $< -o $@
