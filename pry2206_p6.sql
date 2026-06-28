-- if plan inactivo, exception
-- if sub inactiva, exception

-- registrar para cada socio
-- activo pago > 0 = PAGO AL DIA
-- activo no tiene pago o pago 0 = PENDIENTE DE PAGO
-- suspendido pago > 0 = SUSPENDIDO CON PAGO AL DIA
-- suspendido no tiene pago = SOCIO SUSPENDIDO

-- if no pago mensual para socio, plan y periodo, monto pagado = 0

-- registro en pago_mensual con plan y periodo recaudacion = existe pago registrado

-- calcular antiguedad de socio desde fecha de ingreso a la fecha de ejecucion
-- monto por anno

-- 1-3 0.1
-- 3-5 0.15
-- 5-7 0.3
-- 7+ 0.5
-- <1 0

-- producto
-- detalle >>
-- periodo de rec
-- nombre plan
-- run socio -- 00000000-0
-- nombre completo
-- estado socio
-- monto pago
-- antiguedad en annos
-- monto descuento
-- monto final
-- obs pago

-- resumen >>
-- periodo rec
-- nombre plan
-- total socios
-- total recaudacion

--DROP SEQUENCE seq_error;
--
--CREATE SEQUENCE seq_error START WITH 1 INCREMENT BY 1;

-- crear proc que registre errores
-- para errores >>
-- usar seq para id, mensaje oracle, desc del error, nombre del subprograma

CREATE OR REPLACE PROCEDURE registrar_errores (
    id_error       NUMBER,
    oracle_message VARCHAR2,
    error_message  VARCHAR2,
    source_name    VARCHAR2
) IS
BEGIN
    INSERT INTO errores_proceso VALUES ( id_error,
                                         oracle_message,
                                         error_message,
                                         source_name );

    COMMIT;
END;
/

-- crear func que calcule el monto de descuento que se debe aplicar
-- recibe la fecha de ingreso de socio, el monto mensual del plan
-- retorna monto del descuento
-- debe manejar excepciones
-- ingresar el error mediante el proc registra errores
CREATE OR REPLACE FUNCTION get_discount (
    fecha_ingreso DATE,
    monto_mensual NUMBER
) RETURN NUMBER IS
    discount NUMBER;
    age      NUMBER;
BEGIN
    discount := 0;
    age := get_age(fecha_ingreso);
    CASE
        WHEN age BETWEEN 1 AND 3 THEN
            discount := 0.1;
        WHEN age BETWEEN 3 AND 5 THEN
            discount := 0.15;
        WHEN age BETWEEN 5 AND 7 THEN
            discount := 0.3;
        WHEN age > 7 THEN
            discount := 0.5;
        ELSE
            age := 0;
    END CASE;

    RETURN floor(discount * monto_mensual);
EXCEPTION
    WHEN OTHERS THEN
        registrar_errores(seq_error.nextval, sqlerrm, 'HUBO UN ERROR', 'get_discount');
END;
/

-- crear func que calcule antiguedad de socio expresada en annos completos
-- recibe como parametro la fecha del socio
-- retorna antiguedad en annos
-- if <0 then 0
-- debe manejar execpciones
CREATE OR REPLACE FUNCTION get_age (
    fecha_ingreso DATE
) RETURN NUMBER IS
    age NUMBER;
BEGIN
    age := floor(months_between(sysdate, fecha_ingreso) / 12);
    IF age < 0 THEN
        age := 0;
    END IF;
    RETURN age;
EXCEPTION
    WHEN OTHERS THEN
        registrar_errores(seq_error.nextval, sqlerrm, 'HUBO UN ERROR', 'get_age');
END;
/
-- crear proc que consulte el pago mensual
-- recibe como parametro id socio, id plan y periodo rec
-- retorna mediante parametros de salida monto pagado, estado socio, obs
-- obs meidante varray
-- consulta pago mensual > estado > busca en pago mensual
-- if pago > retorna monto > asigna obs
-- if not pag > retorna 0 > asigna obs
-- menaja excepciones
-- NO_DATA_FOUND > no existe pago reg
-- TOO_MANY_ROWS > existe mas de un pago para la misma combinacion de socio plan y periodo
-- OTHERS general
CREATE OR REPLACE PROCEDURE consult_pago_mensual (
    v_id_socio    IN NUMBER,
    v_id_plan     IN NUMBER,
    v_periodo_num IN NUMBER,
    monto_pagado  OUT NUMBER,
    estado_socio  OUT VARCHAR2,
    observacion   OUT VARCHAR2
) IS

    TYPE observaciones_type IS
        VARRAY(4) OF VARCHAR2(100);
    observaciones observaciones_type := observaciones_type('PAGO AL DIA', 'PENDIENTE DE PAGO', 'SUSPENDIDO CON PAGO AL DIA', 'SOCIO SUSPENDIDO'
    );
BEGIN
    SELECT
        estado
    INTO estado_socio
    FROM
        socio
    WHERE
        id_socio = v_id_socio;

    SELECT
        nvl(monto_final, 0)
    INTO monto_pagado
    FROM
        pago_mensual
    WHERE
            id_socio = v_id_socio
        AND id_plan = v_id_plan
        AND periodo = v_periodo_num;

    IF estado_socio = 'ACTIVO' THEN
        IF monto_pagado > 0 THEN
            observacion := observaciones(1);
        ELSE
            observacion := observaciones(2);
        END IF;
    ELSE
        IF monto_pagado > 0 THEN
            observacion := observaciones(3);
        ELSE
            observacion := observaciones(4);
        END IF;
    END IF;

EXCEPTION
    WHEN no_data_found THEN
        monto_pagado := 0;
        IF estado_socio = 'ACTIVO' THEN
            observacion := observaciones(2);
        ELSE
            observacion := observaciones(4);
        END IF;

        registrar_errores(seq_error.nextval, sqlerrm, 'NO EXISTE PAGO PARA SOCIO ' || v_id_socio, 'consult_pago_mensual');
    WHEN too_many_rows THEN
        registrar_errores(seq_error.nextval, sqlerrm, 'PAGO DUPLICADO PARA '
                                                      || v_id_socio
                                                      || ' | '
                                                      || v_id_plan
                                                      || ' | '
                                                      || v_periodo_num, 'consult_pago_mensual');
    WHEN OTHERS THEN
        registrar_errores(seq_error.nextval, sqlerrm, 'ERROR GENERICO PARA ' || v_id_socio, 'consult_pago_mensual');
END;
/

-- crear proc general que coordina el proceso
-- recibe periodo de facturacion en formato yyyymm
-- antes de procesar valida que no haya exista en tabla resumen
-- if existe RAISE_APLICATION_ERROR
-- usar cursor para recorrer planes
-- por cada plan validar estado,
-- if inactivo RAISE_APLICATION_ERROR
-- usar cursor con parametro para recorrer socios y subs
-- if sub INACTIVO RAISE_APLICATION_ERROR
-- then continue
-- escribe detalle usando el resto de las cosas
-- por cada plan activo, el proceso inserta registro en resumen con la data
-- confirma los cambios con commit solo si sale todo bien
-- if OTHERS > rollback
CREATE OR REPLACE PROCEDURE main_loop (
    periodo_fac NUMBER
) IS

    CURSOR r_planes IS
    SELECT
        pgym.id_plan,
        pgym.nombre_plan,
        pgym.estado
    FROM
        plan_gimnasio pgym
    ORDER BY
        id_plan ASC;

    v_plan            r_planes%rowtype;
    CURSOR r_socio_sub_plan (
        p_plan NUMBER
    ) IS
    SELECT
        soc.id_socio,
        soc.rut_socio,
        soc.dvrun,
        soc.pnombre_soc,
        soc.snombre_soc,
        soc.appaterno_soc,
        soc.apmaterno_soc,
        soc.fecha_ingreso,
        sub.id_suscripcion,
        sub.id_plan,
        sub.fecha_inicio,
        sub.estado
    FROM
             socio soc
        INNER JOIN suscripcion sub ON sub.id_socio = soc.id_socio
    WHERE
        sub.id_plan = p_plan
    ORDER BY
        soc.rut_socio ASC;

    v_socio_sub       r_socio_sub_plan%rowtype;
    -- auto
    monto_pagado      NUMBER;
    estado_socio      detalle_recaudacion_mensual.estado_socio%TYPE;
    observacion       detalle_recaudacion_mensual.observacion_pago%TYPE;
    -- process 
    error_status      NUMBER := 0;
    status            NUMBER := 0;
    monto_final       NUMBER;
    nombre_socio      detalle_recaudacion_mensual.socio%TYPE;
    rut_dv_socio      detalle_recaudacion_mensual.rut_socio%TYPE;
    discount          NUMBER;
    age               NUMBER;
    socios_procesados NUMBER;
    total_recaudacion NUMBER;
    nombre_plan       resumen_recaudacion_mensual.plan%TYPE;
    -- exceptions
    plan_inactivo EXCEPTION;
    PRAGMA exception_init ( plan_inactivo, -20998 );
    sub_inactiva EXCEPTION;
    PRAGMA exception_init ( sub_inactiva, -20997 );
    no_need EXCEPTION;
    PRAGMA exception_init ( no_need, -20996 );
BEGIN
    -- se pide truncar pero tambien revisar un dato... ?!!?
    EXECUTE IMMEDIATE 'TRUNCATE TABLE detalle_recaudacion_mensual';
    EXECUTE IMMEDIATE 'TRUNCATE TABLE resumen_recaudacion_mensual';
    EXECUTE IMMEDIATE 'TRUNCATE TABLE errores_proceso';
    SELECT
        COUNT(*)
    INTO status
    FROM
        resumen_recaudacion_mensual
    WHERE
        periodo = periodo_fac;

    IF status > 0 THEN
        raise_application_error(-20996, 'HAY DATA PARA EL PERIODO SELECCIONADO');
    END IF;
    FOR v_plan IN r_planes LOOP
        BEGIN
        -- reset
            socios_procesados := 0;
            total_recaudacion := 0;
            nombre_plan := '';
            IF v_plan.estado = 'INACTIVO' THEN
                raise_application_error(-20998, 'PLAN INACTIVO ' || v_plan.id_plan);
            ELSE
                FOR v_socio_sub IN r_socio_sub_plan(v_plan.id_plan) LOOP
                    BEGIN
                -- reset
                        monto_pagado := 0;
                        estado_socio := '';
                        observacion := '';
                        discount := 0;
                        age := 0;
                        nombre_socio := '';
                        rut_dv_socio := '';
                        IF v_socio_sub.estado = 'INACTIVO' THEN
                            raise_application_error(-20997, 'SUSCRIPCION INACTIVA ' || v_socio_sub.id_suscripcion);
                        ELSE
                            consult_pago_mensual(v_socio_sub.id_socio, v_plan.id_plan, periodo_fac, monto_pagado, estado_socio,
                                                 observacion);

                            nombre_socio := v_socio_sub.pnombre_soc
                                            || ' '
                                            || v_socio_sub.snombre_soc
                                            || ' '
                                            || v_socio_sub.appaterno_soc
                                            || ' '
                                            || v_socio_sub.apmaterno_soc;

                            rut_dv_socio := v_socio_sub.rut_socio
                                            || '-'
                                            || v_socio_sub.dvrun;
                            age := get_age(v_socio_sub.fecha_ingreso);
                            discount := get_discount(v_socio_sub.fecha_ingreso, monto_pagado);
                            monto_final := monto_pagado - discount;
                    -- insert data
                            INSERT INTO detalle_recaudacion_mensual (
                                periodo,
                                plan,
                                rut_socio,
                                socio,
                                estado_socio,
                                monto_pago,
                                antiguedad,
                                monto_descuento,
                                monto_final,
                                observacion_pago
                            ) VALUES ( periodo_fac,
                                       v_plan.nombre_plan,
                                       rut_dv_socio,
                                       nombre_socio,
                                       estado_socio,
                                       monto_pagado,
                                       age,
                                       discount,
                                       monto_final,
                                       observacion );

                        END IF;

                    EXCEPTION
                        WHEN sub_inactiva THEN
                            registrar_errores(seq_error.nextval, sqlerrm, 'SUSCRIPCION INACTIVA', 'main_loop.r_planes');
                    END;
                END LOOP;
            -- check data for insert
                SELECT
                    COUNT(rut_socio)
                INTO socios_procesados
                FROM
                    detalle_recaudacion_mensual
                WHERE
                        periodo = periodo_fac
                    AND plan = v_plan.nombre_plan;

                SELECT
                    nvl(
                        sum(monto_final),
                        0
                    )
                INTO total_recaudacion
                FROM
                    detalle_recaudacion_mensual
                WHERE
                        periodo = periodo_fac
                    AND plan = v_plan.nombre_plan;

                nombre_plan := v_plan.nombre_plan;
            -- insert data
                INSERT INTO resumen_recaudacion_mensual (
                    periodo,
                    plan,
                    socios_procesados,
                    total_recaudacion
                ) VALUES ( periodo_fac,
                           nombre_plan,
                           socios_procesados,
                           total_recaudacion );

            END IF;

        EXCEPTION
            WHEN plan_inactivo THEN
                registrar_errores(seq_error.nextval, sqlerrm, 'PLAN INACTIVO', 'main_loop.r_planes');
            WHEN OTHERS THEN
                error_status := 1;
                registrar_errores(seq_error.nextval, sqlerrm, 'ERROR NO MANEJADO', 'main_loop.r_planes');
        END;
    END LOOP;

    IF error_status > 0 THEN
        ROLLBACK;
    ELSE
        COMMIT;
    END IF;
EXCEPTION
    WHEN no_need THEN
        dbms_output.put_line(sqlerrm);
END;
/

-- ejecucion con fecha
DECLARE
    check_date_number NUMBER;
BEGIN
    check_date_number := TO_NUMBER ( to_char(
        add_months(sysdate, -1),
        'yyyymm'
    ) );

    main_loop(check_date_number);
END;
/