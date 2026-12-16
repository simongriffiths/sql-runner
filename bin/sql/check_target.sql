set define on verify off termout off
column 2 new_value 2
select '' "2" from dual where rownum = 0;
set termout on
begin
    if user <> upper('&1')
       or instr(upper(sys_context('userenv', 'db_name')), upper('&2')) = 0 then
        raise_application_error(-20992, 'Connected to ' || user || '@'
            || sys_context('userenv', 'db_name') || ', expected &1 &2');
    end if;
end;
/
set define off verify on
