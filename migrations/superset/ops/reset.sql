-- 仅用于本地演练复位：删除 Superset 语义层演示对象与蓝绿元数据
-- 不触碰 Superset 自身的系统表与其他 dashboard

DO $$
DECLARE
    v_dashboard integer;
BEGIN
    FOR v_dashboard IN
        SELECT id FROM public.dashboards WHERE slug IN ('orders-overview', 'customer-segments')
    LOOP
        DELETE FROM public.dashboards WHERE id = v_dashboard;
    END LOOP;

    DELETE FROM public.slices
    WHERE datasource_id IN (SELECT id FROM public.tables WHERE schema = 'report');

    DELETE FROM public.tables WHERE schema = 'report';
END;
$$;

DROP SCHEMA IF EXISTS report CASCADE;
DROP SCHEMA IF EXISTS bluegreen CASCADE;
